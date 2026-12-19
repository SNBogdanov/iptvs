import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../data/app_database.dart';
import '../data/app_settings_store.dart';
import '../data/diagnostics_log.dart';
import 'aspect_mode.dart';
import 'auto_switch.dart';
import 'buffer_preset.dart';
import '../data/net.dart';
import '../data/proxy_config.dart';
import '../data/stream_kind.dart';
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../widgets/channel_number_chip.dart';
import 'channel_number_entry.dart';
import 'channel_owner.dart';
import 'channel_dwell.dart';
import 'hwdec_policy.dart';
import 'ios_engine.dart';
import 'player_guide_request.dart';
import 'live_zap_controller.dart';
import 'vod_step_session.dart';
import 'mpv_options.dart';
import 'player_overlay.dart';
import 'double_tap_action.dart';
import 'player_chrome_prefs.dart';
import 'player_controls_prefs.dart';
import 'resource_counters.dart';
import 'linux_native_session.dart';
import 'playback_audio_session.dart';
import 'tray.dart';
import 'zap_command.dart';
import 'next_video_policy.dart';
import 'zap_quick_list.dart';

/// Buffering/dropped this long before a non-forced live reconnect fires.
/// Mirrors Android's `ReconnectPolicy.STALL_RECONNECT_MS`.
const int kReconnectStallMs = 8000;

/// Cap on the attempt-scaled backoff between repeated reconnect attempts.
/// Mirrors Android's `ReconnectPolicy.MAX_BACKOFF_MS`.
const int kReconnectMaxBackoffMs = 30000;

/// The marker a panel puts in an HLS manifest for a channel it will **not**
/// serve: the playlist answers HTTP 200 but points at
/// `…?serve_not_available&id=<id>`, so mpv treats it as a live stream and raises
/// no error — it just keeps fetching that dead URL forever. In a zapping mode
/// the player probes the manifest for this and skips the channel instead.
const String kUnavailableManifestMarker = 'serve_not_available';

/// Whether [url] is an HLS manifest worth probing for
/// [kUnavailableManifestMarker]. A raw MPEG-TS/MP4 stream is not a manifest and
/// can be large, so it is never fetched just to look at it.
bool looksLikeHlsManifest(String url) => looksLikeHlsPlaylistUrl(url);

/// Minimum gap (ms) required since the last reconnect attempt before the next
/// may fire. [priorAttempts] is the number of reconnect attempts already made
/// (0 before the first). A forced reconnect (a hard player error / native
/// drop) always uses the base stall threshold instead of scaling with the
/// attempt count. This is the pure Dart mirror of Android's
/// `ReconnectPolicy.minGapMs`, shared by the embedded/Windows watchdog, the
/// Linux-native IPC watchdog, and the live preview's clean-EOF restart
/// (`LivePreviewController`) so every recovery path backs off identically.
int reconnectMinGapMs({
  required int priorAttempts,
  required bool force,
  int stallMs = kReconnectStallMs,
  int maxBackoffMs = kReconnectMaxBackoffMs,
}) => force ? stallMs : ((priorAttempts + 1) * stallMs).clamp(0, maxBackoffMs);

/// Whether a media_kit `completed` event should trigger a live reconnect.
/// A clean server-side EOF surfaces as mpv `eof-reached` → `completed=true`
/// with `buffering=false`, so the buffering-gated stall watchdog can never see
/// it. A non-HLS live stream gets `reconnect_at_eof` so ffmpeg absorbs that EOF
/// itself; this predicate is the fallback for every shape that does not (HLS,
/// and any engine that ignores the option). Live treats it as a drop, mirroring
/// the Linux-native `end-file` drop signal; VOD completing is a legitimate end
/// of playback.
///
/// [nativeSessionActive] means specifically that a *separate* engine owns
/// playback while the media_kit `_player` sits **idle**, so a `completed` event
/// from `_player` describes a stopped engine, not the stream — the Linux native
/// mpv process, and the Android native HDR Activity. It must **not** be set for
/// the **Windows** native HWND path: there the same media_kit `_player` still
/// plays (mpv presents through the HWND surface via a `vo` swap), so its
/// `completed` genuinely describes a clean live EOF and must reconnect (the
/// reopen path is proven — `_goToLive`/`_reconnectLive` reopen `_player` on the
/// Windows native surface). See docs/player.md "Live auto-reconnect".
bool shouldReconnectOnCompleted({
  required bool completed,
  required bool isLive,
  required bool nativeSessionActive,
}) => completed && isLive && !nativeSessionActive;

/// Whether the live watchdog should reload the stream on this tick.
///
/// Two stall shapes reach it, and they differ only in patience:
///
/// - **buffering** — an underrun the loader may still recover from, so it is
///   given [stallMs] before a reload is worth the provider round trip;
/// - **ended** — a clean server-side EOF, where there is nothing left to
///   recover: mpv sits at `eof-reached` and no amount of waiting produces
///   another byte. Threshold 0.
///
/// The ended case exists because the EOF listener is **edge-triggered** while
/// [reconnectMinGapMs] is not. A `completed` event arriving inside the
/// rate-limit window (a stream that drops again within 8 s of the last
/// reconnect, which is exactly what a provider cutting the link on a timer
/// looks like) was dropped and never reconsidered: the buffering-gated poll
/// only ever read `buffering`, which is **false** at EOF. The stream stayed
/// dead with no indicator and no further attempt. Android never had this —
/// `PlayerUiState.ended` is a *level*, re-read on every tick — so the fix is
/// to give Dart the same level (`_endedPending`) rather than a second edge.
bool shouldReloadStalledLive({
  required bool buffering,
  required bool endedPending,
  required int stalledForMs,
  int stallMs = kReconnectStallMs,
}) {
  if (endedPending) return true;
  if (!buffering) return false;
  return stalledForMs >= stallMs;
}

/// Whether the VOD resume seek should be applied to the media_kit `_player`
/// once its duration is known.
///
/// [nativeSessionActive] carries exactly the meaning it has in
/// [shouldReconnectOnCompleted] — a *separate* engine owns playback and this
/// `_player` is idle — and the same **Windows exception applies**, which is why
/// this predicate exists at all rather than reusing `_nativePlaybackLaunched`
/// directly. That flag starts **true** on Windows for every non-preview open
/// (`_usesWindowsNativeSurface`), yet the Windows native HWND surface is still
/// this same `_player` presenting through a `vo` swap. Gating the resume seek on
/// it therefore suppressed the seek for *every* Windows VOD — positions were
/// saved correctly (`_persistPlaybackPosition` gates on Android/iOS only) but
/// never restored, so "Continue watching" always restarted from zero.
///
/// The engines that genuinely own their own playback receive the resume point
/// up front instead, and must not be seeked here: Android/iOS native players
/// via the `resumeMs` open payload, and the Linux native mpv process via
/// `--start=`.
bool shouldApplyEmbeddedResume({
  required Duration? pendingResume,
  required Duration duration,
  required bool nativeSessionActive,
}) =>
    pendingResume != null &&
    !nativeSessionActive &&
    duration > Duration.zero &&
    pendingResume < duration;

/// How long an iOS AVPlayer→mpv fallback may sit deferred *invisibly* before
/// the route stops waiting in silence and puts a Retry affordance on screen.
///
/// This is the value that makes the deferral un-stuck-able. Every automatic
/// wake path (Flutter lifecycle edges, the native `hostVisibility` event, the
/// 1 Hz re-evaluation poll) is a *prediction* that the app is visible again;
/// a user tapping Retry is **proof**, because an off-screen route cannot be
/// tapped. So the worst case degrades from "playback is silently dead forever"
/// to "one tap", with no dependency on any UIKit→`AppLifecycleState` mapping
/// being correct. Long enough that a control-centre pull or a two-second app
/// switch never flashes an error; short enough that a genuinely wrong
/// visibility predicate is obvious immediately.
const Duration kIosFallbackSurfaceAfter = Duration(seconds: 10);

/// User-facing text for a fallback that has been deferred long enough to
/// surface (see [kIosFallbackSurfaceAfter]). Deliberately carries no URL, no
/// AVFoundation error text and no engine name — `engineFailed` payloads embed
/// the failing locator, which carries provider credentials.
const String kIosFallbackDeferredMessage =
    'Playback was interrupted while the app was in the background.';

/// What to do *right now* with an iOS AVPlayer→mpv fallback that has been
/// accepted but not yet started.
enum IosFallbackAction {
  /// Safe to reopen on the embedded media_kit/libmpv surface immediately.
  run,

  /// Not safe yet, and not yet worth bothering the user about — keep waiting.
  wait,

  /// Not safe yet, and it has been unsafe long enough that continuing to wait
  /// invisibly would be indistinguishable from a hang. Put the error/Retry
  /// overlay up **and keep waiting** — whichever happens first (a safe window
  /// or a tap) recovers playback.
  surface,
}

/// Decides whether a pending iOS AVPlayer→mpv fallback may open libmpv now.
///
/// The reopen must not happen while nothing of this route is on screen:
/// libmpv would take a provider connection (single-connection accounts) and
/// start decoding — with background audio enabled for PiP, audibly — behind
/// the launcher or a PiP window, and media_kit's iOS GLES render context is
/// exactly the thing whose teardown/creation races (upstream #1361) when the
/// Flutter raster thread isn't running. See docs/ios.md "engineFailed is a
/// cross-language handoff".
///
/// **Three independent opinions, any one of which can veto** — belt and
/// braces, because no single one of them is trustworthy on its own:
///
/// - [nativePipActive] — `AVPictureInPictureController.isPictureInPictureActive`,
///   read in Swift at emit time. **Flutter cannot see PiP at all**, and PiP is
///   the realistic trigger for a mid-playback `engineFailed`, so this is the
///   only *authoritative* answer to the question the deferral was written for.
/// - [nativeAppActive] — `UIApplication.shared.applicationState == .active`,
///   also read in Swift. Guards the direction where Flutter's lifecycle is
///   stale or was never delivered: the player is presented `.overFullScreen`
///   precisely so that opening it does **not** fire a Flutter lifecycle
///   transition, which means Flutter's view of foregroundedness around the
///   native player is untrusted by construction.
/// - [flutterLifecycle] — Flutter's own state. Kept as the conservative
///   third opinion: anything other than `resumed` vetoes.
///
/// **A `null` opinion is an absence, not a veto.** Swift may omit either
/// native fact (an older/partial `IptvsPlayerViewController`, or a plugin
/// build with no PiP provider registered yet), and `lifecycleState` is null
/// before the first lifecycle message. Treating absence as "unsafe" would
/// manufacture exactly the silent stall this function exists to prevent, so
/// only an explicit `false`/non-`resumed` blocks.
///
/// [deferredFor] is the time since the fallback was first deferred; once it
/// reaches [surfaceAfter] the answer stops being a silent [IosFallbackAction.wait].
IosFallbackAction decideIosFallbackAction({
  required AppLifecycleState? flutterLifecycle,
  required bool? nativeAppActive,
  required bool? nativePipActive,
  required Duration deferredFor,
  Duration surfaceAfter = kIosFallbackSurfaceAfter,
}) {
  final blocked =
      nativePipActive == true ||
      nativeAppActive == false ||
      (flutterLifecycle != null &&
          flutterLifecycle != AppLifecycleState.resumed);
  if (!blocked) return IosFallbackAction.run;
  return deferredFor >= surfaceAfter
      ? IosFallbackAction.surface
      : IosFallbackAction.wait;
}

/// Well-known iOS audio-session client identifiers, mirroring Swift's
/// `AudioSessionClientId`
/// (`packages/iptvs_ios_player/ios/Core/Sources/IptvsPlayerCore/AudioSessionPolicy.swift`).
///
/// The plugin keys its claimant **set** by these exact strings, so a typo here
/// is not a compile error on either side — it is silently a fourth client that
/// nothing ever releases, leaving the process-wide session active forever.
abstract final class IosAudioSessionClient {
  /// The embedded media_kit/libmpv fullscreen surface — the AVPlayer fallback
  /// engine, and the only engine for containers AVPlayer can't take.
  static const String embeddedPlayer = 'embeddedPlayer';

  /// The live preview engine (`LivePreviewController`). Muted by default, but
  /// it still decodes and still holds a provider connection, so it must
  /// **release on app pause** while the fullscreen player keeps its claim —
  /// the asymmetry `UIBackgroundModes = [audio]` makes load-bearing
  /// (docs/ios.md "Other work required").
  static const String livePreview = 'livePreview';
}

/// One engine's claim on the process-wide iOS `AVAudioSession`.
///
/// Since the `iosManageAudioSession: false` pin (docs/ios.md Constraint 1) mpv
/// no longer activates the session itself, and the plugin's `IosAudioSession`
/// is the process's **only** owner — so an mpv-routed stream (every
/// extension-less Stalker locator, every raw `.ts`, and the live preview on
/// every iOS build) is *silent* until Dart claims a session on its behalf.
///
/// Claims are keyed by [clientId] rather than reference-counted: acquire and
/// release are idempotent and order-independent, and only an empty→non-empty
/// transition activates the real session (non-empty→empty deactivates it).
/// That is precisely what lets the presented AVPlayer controller's claim and
/// the embedded engine's claim overlap across an `engineFailed` handoff without
/// either one silencing the other.
///
/// This object holds **at most one** claim for [clientId] and is a no-op off
/// iOS ([enabled] defaults to `Platform.isIOS`).
///
/// **The failure bias is deliberate:** a throwing `acquire` still marks the
/// claim held, so the matching `release` is still sent on teardown. Releasing
/// an id the plugin never recorded is a documented no-op; *skipping* a release
/// leaves the session active for the rest of the process and stops other apps
/// resuming their audio.
class IosAudioSessionClaim {
  /// [enabled] defaults to `Platform.isIOS`, which is what makes every call
  /// site inert on every other platform without a guard of its own; tests pass
  /// it explicitly (together with a [channel] they can mock) to exercise the
  /// balance rules on the host.
  IosAudioSessionClaim(
    this.clientId, {
    this.channel = _defaultChannel,
    bool? enabled,
    this.onLogMessage,
  }) : _enabled = enabled ?? Platform.isIOS;

  /// The shared inbound/outbound native player channel. Same name the Android
  /// Activity and the Windows GDI overlay use — the audio session is one more
  /// method on it, not a new channel (and therefore not a new
  /// `ChannelHandlerOwner` surface).
  static const MethodChannel _defaultChannel = MethodChannel(
    'iptvs/native_hdr_player',
  );

  final String clientId;
  final MethodChannel channel;

  /// Where a platform failure is reported. Already redacted by the caller —
  /// see [_apply].
  final void Function(String message)? onLogMessage;

  final bool _enabled;

  bool _held = false;

  /// Whether this object currently believes it holds the claim. Exposed for
  /// tests and for balance assertions; the plugin's set is the real authority.
  bool get isHeld => _held;

  /// Claim the session for [clientId]. Idempotent — a second call while the
  /// claim is already held sends nothing.
  Future<void> acquire() => _apply(true);

  /// Drop [clientId]'s claim. Idempotent, and safe to call on a route that
  /// never acquired.
  Future<void> release() => _apply(false);

  Future<void> _apply(bool held) async {
    if (!_enabled || _held == held) return;
    // Flipped *before* the await so two calls landing in the same turn can't
    // both fire the platform call, and so a failed acquire still leaves a
    // release owed (see the failure bias in the class doc).
    _held = held;
    final method = held ? 'acquireAudioSession' : 'releaseAudioSession';
    try {
      // The reply is deliberately ignored. This channel is process-static and
      // token-owned (`ChannelHandlerOwner`), so a superseded owner's call comes
      // back null, and the plugin answers `false` — rather than throwing — for
      // a payload it can't use. Neither is actionable here.
      await channel.invokeMethod<bool>(method, {'client': clientId});
    } on MissingPluginException {
      // No plugin registered on this build/platform: nothing owns a session to
      // claim, and nothing is playing through one either.
    } catch (error) {
      // Platform error text can embed a locator (credentials in the path).
      onLogMessage?.call(
        'ios audio session $method failed: ${redactText('$error')}',
      );
    }
  }
}

/// Pure dynamic-range label from colorimetry (gamma/primaries/matrix). Shared
/// by the embedded/Windows path (media_kit [VideoParams]), the native Linux
/// path ([LinuxHdrColorimetry] read over mpv's IPC), and [isHdrColorimetry] —
/// same PQ/HLG/BT.2020/Dolby-Vision precedence either way. [hdr10Plus] only
/// distinguishes the two PQ labels; both are HDR.
@visibleForTesting
String dynamicRangeLabelFrom({
  String? gamma,
  String? primaries,
  String? matrix,
  bool hdr10Plus = false,
}) {
  final g = gamma?.toLowerCase() ?? '';
  final p = primaries?.toLowerCase() ?? '';
  final m = matrix?.toLowerCase() ?? '';
  if (m.contains('dolby') || g.contains('dolby')) return 'Dolby Vision';
  if (g.contains('pq')) return hdr10Plus ? 'HDR10+ · PQ' : 'HDR10 · PQ';
  if (g.contains('hlg')) return 'HLG';
  if (p.contains('2020')) return 'HDR · BT.2020';
  if (g.isEmpty && p.isEmpty) return '';
  return 'SDR';
}

/// Whether these colorimetry params describe an HDR source (PQ/HLG/Dolby
/// Vision, or a BT.2020 primaries signal). Drives the Linux Wayland
/// native-mpv escalation (`_PlayerScreenState._maybeEscalateLinuxNative`) and
/// feeds `decideFullscreenHandoff`'s `streamLikelyHdr` in
/// `channel_list_screen.dart`. Derived from [dynamicRangeLabelFrom] so the
/// HDR/SDR precedence stays single-sourced.
bool isHdrColorimetry({String? gamma, String? primaries, String? matrix}) {
  final label = dynamicRangeLabelFrom(
    gamma: gamma,
    primaries: primaries,
    matrix: matrix,
  );
  return label.isNotEmpty && label != 'SDR';
}

/// Identifies what's playing for the VOD resume store: where to save
/// positions and where to resume from. Absent for live streams and anything
/// the caller doesn't want remembered.
class PlaybackContext {
  final AppDatabase db;
  final String sourceId;
  final ContentKind kind;
  final String itemId;

  /// Saved position to resume at (read by the caller before pushing the
  /// player); null/zero plays from the top.
  final Duration? resumeFrom;

  /// Length of that title as the store knows it (the saved position's own
  /// duration), or null when nothing is stored.
  ///
  /// The chrome draws this total until the engine reports one of its own: a
  /// resumed title used to show its saved position against `0:00` while the
  /// incoming stream was still being prepared — reported as "the known duration
  /// isn't taken into account, the progress is drawn as 2 minutes out of 0".
  final Duration? resumeDuration;

  /// Resume lookup that was still pending when the player route opened (the
  /// launch path caps its wait while a background DB write holds the single
  /// connection). Applied on the shared `_player` when it lands; null in the
  /// normal path where [resumeFrom] is already known.
  final Future<PlaybackPosition?>? pendingResume;

  /// Whether to automatically advance to the next sibling (VOD/series only).
  final bool autoPlayNext;

  /// How to treat the next sibling when it's already been watched.
  final NextVideoPlayedBehavior nextBehavior;

  const PlaybackContext({
    required this.db,
    required this.sourceId,
    required this.kind,
    required this.itemId,
    this.resumeFrom,
    this.resumeDuration,
    this.pendingResume,
    this.autoPlayNext = false,
    this.nextBehavior = NextVideoPlayedBehavior.resumeOrSkip,
  });
}

/// Plays a resolved [StreamInfo] using media_kit (libmpv under the hood, so it
/// handles HEVC / AC-3 / MPEG-TS that an HTML video element can't). Controls
/// are media_kit's adaptive set, themed to match the app.
class PlayerScreen extends StatefulWidget {
  final String title;
  final StreamInfo stream;

  /// Active source's display name, shown as a badge in the player overlay.
  final String? sourceName;

  /// VOD/catch-up synopsis for the launch item, shown in the chrome when the
  /// user reveals it. Null for live. The stepped-to item's own description wins
  /// once a previous/next or auto-advance moves off the launch item (see
  /// [_PlayerScreenState._vodDescription]).
  final String? description;

  /// The launch [MediaItem] for a VOD/catch-up route. [description] alone cannot
  /// be enriched on demand — the player needs the item to ask [describe] for a
  /// synopsis the provider never supplied.
  final MediaItem? mediaItem;

  /// Resolves a synopsis for a VOD item from cached/enriched metadata, used when
  /// the item carries none of its own (the stepped-to sibling of a title the
  /// provider gave no plot). Host-supplied (`LibraryRepository.describeMedia`)
  /// so the player keeps no repository. Null disables the lookup.
  final Future<String?> Function(MediaItem item)? describe;

  /// EPG now/next for a live channel (a one-shot snapshot taken at play time),
  /// surfaced in the overlay instead of the VOD scrubber. Null for VOD.
  final Programme? epgNow;
  final Programme? epgNext;

  /// An already-open [Player]/[VideoController] to adopt instead of opening
  /// [stream] fresh — passed when coming from a live preview that's already
  /// playing this exact stream, so going fullscreen doesn't restart playback.
  /// [PlayerScreen] does not own an adopted player: it never disposes it, that
  /// stays the caller's responsibility. Ignored on Android when the native HDR
  /// player launches (a separate Activity/hardware surface — no live decode
  /// session can be handed to it) and, on Windows, only skips reopening the
  /// media if the native HDR surface can still be created for the adopted
  /// player; otherwise it falls back to a fresh open.
  final Player? existingPlayer;
  final VideoController? existingController;

  /// Android: the live preview is already playing this exact stream on the
  /// *shared native engine*, and the native fullscreen Activity should adopt
  /// it — moving only the video output to its own surface — instead of
  /// reloading the stream. This is the seamless preview → fullscreen handoff:
  /// audio, decoder and buffer are never interrupted. Mutually exclusive with
  /// [existingPlayer] (that's the media_kit adoption used off Android).
  final bool adoptNativePreview;

  /// VOD resume context — where to persist playback positions and where to
  /// start. Null for live streams (never persisted) and untracked playback.
  final PlaybackContext? playback;

  /// Live-channel favorite integration. [favoriteInitial] seeds the overlay's
  /// star; [onSetFavorite] persists an absolute new state (the host reuses its
  /// existing favorites store, so a toggle here shows up in the channel list on
  /// return). Both are only wired for live channels; when [onSetFavorite] is
  /// null the star isn't shown.
  final bool favoriteInitial;
  final Future<void> Function(bool favorite)? onSetFavorite;

  /// In-player live channel zapping. When non-null this route is on a live
  /// channel that can be changed **without leaving the player**, and the
  /// controller — not this widget's immutable fields — is the authority for
  /// which channel that is: title, source name, EPG, favourite state, aspect
  /// mode, buffering preset and the re-resolve the reconnect watchdog uses all
  /// read through it (see the `_title` / `_epgNow` / `_freshLiveStream`
  /// accessors in the state). The widget fields remain the *initial* values
  /// and the whole answer for VOD / catch-up, which never zap.
  ///
  /// Owned by the caller (`channel_list_screen`), which created it from the
  /// launch list and disposes it when the route pops.
  final LiveZapController? zap;

  /// VOD/series sibling navigation: the playlist this title was launched from
  /// and the resolver that turns a sibling into a playable stream.
  ///
  /// **A separate path from [zap], on purpose.** A live zap swaps inside a
  /// channel list whose ordering, favourites and per-row providers the
  /// controller already owns. VOD has no such list at the route, so a launch
  /// site hands one over here — and it must be the *same* list the user stepped
  /// through in, or the button means something different from the grid.
  ///
  /// The list is a **snapshot at open time**, matching live's launch range: a
  /// sort or category change behind the player is not re-read, because the
  /// route has no controller to re-read it from. The cursor, however, is
  /// mutable state here (see [_vodIndex]) — stepping twice must move twice.
  final VodStepSession? vodStep;

  /// Re-resolves this live channel's stream fresh from the source. Used by the
  /// live reconnect watchdog and "Go to live": Stalker `create_link` URLs
  /// carry single-use/short-lived `play_token`s, so after a portal-side kill
  /// the originally resolved URL is permanently dead — a reload must get a
  /// fresh link ("resolve at play time, never ahead"). When null, reloads fall
  /// back to the original [stream] URL.
  final Future<StreamInfo?> Function()? resolveAgain;

  /// Linux only: go straight to the native mpv path on open instead of the
  /// embedded media_kit surface. Set true by the channel list for the
  /// Wayland+HDR same-channel handoff ([FullscreenHandoff.stopResolveFresh]),
  /// where the preview was already stopped and [stream] re-resolved fresh — the
  /// native mpv process can't adopt an engine, so there's nothing to keep
  /// embedded. When false (zap / EPG grid / VOD / SDR), the screen opens
  /// embedded and escalates *once* to native only if the source reports PQ/HLG
  /// on Wayland (see `_maybeEscalateLinuxNative`). Ignored off Linux and when a
  /// native launch fails (falls back to embedded either way).
  final bool preferLinuxNative;

  /// Windows only: render the adopted preview engine on the **embedded**
  /// media_kit surface (its shared texture) instead of hot-swapping mpv's `vo`
  /// to the native HDR HWND. Set true by the channel list for a same-channel
  /// **SDR** preview handoff, so preview→fullscreen (and back) is seamless — the
  /// same `Player`/`VideoController` keeps rendering, no `vo` reinit, and the
  /// preview is never disposed. HDR streams leave this false and keep the native
  /// HWND path (real D3D11 HDR, at the cost of the reinit beat) — the same
  /// "embedded by default, dedicated surface only when the stream needs it"
  /// policy Linux uses (SDR embedded, HDR native mpv). Ignored off Windows.
  ///
  /// **Every launch site now passes it explicitly** — the default stays false,
  /// because the choice belongs to the caller (it knows whether a preview is
  /// being adopted and whether the stream looks HDR) and the *policy* is the
  /// launch path's, not the widget's: embedded by default on Windows, escalate
  /// to the native HWND once on PQ/HLG ([_maybeEscalateWindowsNative]). It used
  /// to be left at the default by the VOD, catch-up and preview-less live
  /// launches, so **movies and series played in a second window** — mpv's video
  /// goes to its own child HWND, the GDI controls to an owned `WS_POPUP`, and
  /// neither is the Flutter route the window the user is looking at.
  final bool preferWindowsEmbedded;

  /// iOS only: stable content id for the per-session AVPlayer-failure memo
  /// ([IosEngineMemo]). A channel id for live, a media item id for VOD, or a
  /// catch-up-scoped key. When an AVPlayer attempt fails at runtime
  /// (`engineFailed`), this key is marked mpv-only so `selectIosEngine`'s rule
  /// 1 catches the same content on any later open. **Null disables the memo**
  /// for this playback — the fallback still happens, it just isn't remembered,
  /// so a caller with no stable id degrades to "retry AVPlayer next time"
  /// rather than poisoning some other content's routing. Ignored off iOS.
  final String? iosEngineKey;

  /// Debug-only: when non-null (and only honored under [kDebugMode]), passed
  /// through as `soakAutoCloseMs` on the Android native `open` call so the
  /// native Activity self-closes after this many milliseconds — lets
  /// `integration_test/player_soak_test.dart` cycle the player without a real
  /// Back press. Ignored on other platforms and in release builds.
  @visibleForTesting
  static int? debugSoakAutoCloseMs;

  const PlayerScreen({
    super.key,
    required this.title,
    required this.stream,
    this.sourceName,
    this.description,
    this.mediaItem,
    this.describe,
    this.epgNow,
    this.epgNext,
    this.existingPlayer,
    this.existingController,
    this.adoptNativePreview = false,
    this.zap,
    this.vodStep,
    this.playback,
    this.favoriteInitial = false,
    this.onSetFavorite,
    this.resolveAgain,
    this.preferLinuxNative = false,
    this.preferWindowsEmbedded = false,
    this.iosEngineKey,
    this.bufferPreset = BufferPreset.normal,
    this.initialAspectLabel,
    this.initialAspectPinned = false,
    this.onAspectChanged,
    this.onAspectPinned,
  });

  /// The aspect mode this player opens on, as an [AspectMode.label] — the
  /// channel's own pin when it has one, otherwise the device-wide choice. Null
  /// (or a label this build no longer has) falls back to
  /// [defaultAspectModeIndex].
  final String? initialAspectLabel;

  /// Whether [initialAspectLabel] is a **pin for this item** rather than the
  /// device-wide mode. A pinned item keeps its framing while the global mode
  /// changes all the others; the aspect menu's "Use global" clears the pin.
  final bool initialAspectPinned;

  /// Called with the new [AspectMode.label] whenever the user cycles the mode,
  /// so the choice outlives the player.
  ///
  /// Without this the mode reset on every open and anyone who preferred the
  /// non-default re-pressed the button for every channel they started.
  final void Function(String label)? onAspectChanged;

  /// Called when the user pins [label] to this item (a long press on the
  /// aspect button), or with null when they choose "Use global". [itemKey] is
  /// the current VOD item's id (null for live, where the zap controller knows
  /// which channel is playing).
  final Future<void> Function(String? label, String? itemKey)? onAspectPinned;

  /// How much media to hold ahead, chosen per source. Reaches ExoPlayer as a
  /// name on the native `open` payload (its `LoadControl` is a build-time
  /// argument) and mpv as extra properties in [_configureNativePlayer].
  final BufferPreset bufferPreset;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _nativeHdrPlayer = MethodChannel(
    'iptvs/native_hdr_player',
  );
  // Arbitrates the static channel's handler across successive States — e.g.
  // navigation replacing an old route's State before it disposes — so a
  // superseded owner's dispose can never clear a newer owner's handler. See
  // [ChannelHandlerOwner].
  static final ChannelHandlerOwner _hdrOwner = ChannelHandlerOwner(
    _nativeHdrPlayer,
  );
  int? _hdrToken;

  /// This route's claim on the process-wide iOS audio session, held **only**
  /// while the *embedded* media_kit/libmpv surface is what actually plays.
  ///
  /// The presented `IptvsPlayerViewController` manages its own per-instance
  /// claim (`fullscreenPlayer#<uuid>`) from Swift and releases it before
  /// emitting `engineFailed`, so this route must never claim on the AVPlayer
  /// path — only on the embedded fallback ([_open]'s embedded branch) and on
  /// the cross-language `engineFailed` handoff ([_startIosMpvFallback]).
  /// Released once, in [dispose].
  ///
  /// Deliberately **not** released on `AppLifecycleState.paused`: with
  /// `UIBackgroundModes = [audio]` the fullscreen player keeping its claim
  /// behind the launcher is the feature. `LivePreviewController` is the half
  /// that must release there (docs/ios.md "Other work required").
  late final IosAudioSessionClaim _iosAudioSession = IosAudioSessionClaim(
    IosAudioSessionClient.embeddedPlayer,
    channel: _nativeHdrPlayer,
    onLogMessage: _logPlayback,
  );

  // Ceilings for the lifecycle-critical native calls. Without these, a native
  // side that connects but never replies (surface creation wedged, engine
  // init hung) would leave the awaiting Dart future pending forever — the
  // player route couldn't fall back to the embedded surface or be popped, so
  // the app looks frozen. On timeout we take the same fallback path as an
  // unavailable/failed native player.
  static const Duration _nativeOpenTimeout = Duration(seconds: 10);
  static const Duration _nativeExitTimeout = Duration(seconds: 3);

  late final Player _player = _createPlayer();

  // An adopted player was already counted by whoever constructed it (e.g.
  // LivePreviewController._createPlayer) — only count one built fresh here.
  Player _createPlayer() {
    final existing = widget.existingPlayer;
    if (existing != null) return existing;
    ResourceCounters.incMediaKitPlayers();
    return Player(
      configuration: PlayerConfiguration(
        vo: _usesWindowsNativeSurface ? 'null' : null,
        osc: _usesWindowsNativeSurface,
        // 64 MB forward demuxer cache (default is 32) — smoother VOD seeking.
        bufferSize: 64 * 1024 * 1024,
        logLevel: MPVLogLevel.warn,
        // iOS: mpv's `ao_audiounit` driver unconditionally calls
        // `AVAudioSession.setActive:` YES/NO on init and dispose, and the audio
        // session is *process-wide* — so an mpv engine starting or tearing down
        // would clobber the AVPlayer engine's session state (background audio,
        // lock-screen controls). Upstream's opt-out (media-kit/media-kit #1419,
        // the git pin in pubspec.yaml) **defaults to true**, so this must be set
        // explicitly at every PlayerConfiguration site — there are exactly two,
        // here and `LivePreviewController._createPlayer`. Inert off iOS.
        iosManageAudioSession: false,
      ),
    );
  }

  /// iOS engine choice for this playback, decided once from the resolved URL
  /// (plus the per-session AVPlayer-failure memo) — the iOS counterpart of
  /// `HdrPlayerActivity`'s Exo-default/mpv-fallback split, except the decision
  /// is made in Dart because the trigger is the container. Null off iOS.
  ///
  /// Not `final`: a Swift-detected AVPlayer failure (`engineFailed`) flips this
  /// to [IosPlaybackEngine.mpv] and reopens on the embedded surface — see
  /// [_handleIosEngineFailed].
  late IosPlaybackEngine? _iosEngine = Platform.isIOS
      ? selectIosEngine(
          url: widget.stream.url,
          memoKey: widget.iosEngineKey,
          forcedMpv: IosEngineMemo.forcedMpv,
        )
      : null;

  /// True while the natively presented `IptvsPlayerViewController` (AVPlayer /
  /// `AVPlayerLayer`) owns playback, so this route renders nothing and the
  /// embedded media_kit surface is never built.
  bool get _usesIosAvPlayer => _iosEngine == IosPlaybackEngine.avPlayer;

  /// The embedded (texture) video output. **Deliberately `late`**: reading it
  /// is what constructs it, and constructing a [VideoController] is not free —
  /// on Android it means an `Utils.IsEmulator` channel round-trip, a decoder
  /// query, a SurfaceTexture/ANativeWindow allocation and ~10 mpv property
  /// sets, all on the main isolate during the exact frames that decide
  /// time-to-first-frame. Android's happy path never renders this surface (the
  /// native HDR Activity owns playback), so nothing must read this field until
  /// the embedded fallback is actually taking over — see
  /// [_ensureEmbeddedController] and the ordering in [_playbackSurface].
  late final VideoController? _controller = _usesWindowsNativeSurface
      ? null
      : (widget.existingController ??
            VideoController(
              _player,
              configuration: VideoControllerConfiguration(
                // `embeddedHwdec()`, not a Linux-only literal. media_kit's
                // *native* controller substitutes `auto` when this is null
                // (`native_video_controller/real.dart`: `hwdec:
                // configuration.hwdec ?? 'auto'`) - `auto-safe` is the Android
                // controller's default, not the desktop one - so the null this
                // used to pass on Windows silently bought the permissive
                // zero-copy path and the green bottom band with it, on the
                // fullscreen surface only: the preview already went through
                // this policy. The override file/env still wins, and mobile
                // still gets null so its own controller keeps deriving the
                // right value.
                hwdec: embeddedHwdec(),
              ),
            ));

  /// Forces the lazily-built [_controller] into existence. Called on the
  /// embedded-fallback path *before* [_configureNativePlayer] applies the
  /// embedded mpv options, because [VideoController] creation sets `vo`/`hwdec`
  /// itself (see `kEmbeddedAndroidVideoOptions`) — keeping it ahead of the
  /// option sweep preserves the ordering the embedded path has always had.
  VideoController? _ensureEmbeddedController() => _controller;
  final GlobalKey<PlayerVideoSurfaceState> _embeddedSurfaceKey = GlobalKey();

  /// False when [_player] was adopted from an existing preview — it's owned by
  /// the caller (e.g. [LivePreviewController]), so this screen must never
  /// dispose it.
  bool get _ownsPlayer => widget.existingPlayer == null;

  /// True once this screen has re-pointed an adopted player's video output at
  /// the Windows native HDR surface. That leaves the player's mpv `vo`/`wid`
  /// pointed at a surface this route is about to tear down, so it's no longer
  /// safe for the caller to keep using for embedded (texture) rendering —
  /// reported back via the pop result so the caller discards it.
  bool _didWindowsHotSwap = false;
  final List<StreamSubscription<dynamic>> _subs = [];
  String? _error;
  late final bool _isLive = widget.stream.isLive;

  /// Which Settings → Proxy stream switch this route answers to.
  ///
  /// Fixed for the life of the route: live zapping never changes kind, and VOD
  /// stepping stays inside the kind it launched in. The item's own kind wins,
  /// then the playback context's (a route tracks its item), and a plain URL
  /// with neither falls back to Movies.
  StreamKind get _streamKind {
    if (_isLive) return StreamKind.live;
    final kind = widget.mediaItem?.kind ?? widget.playback?.kind;
    return kind == null ? StreamKind.movie : streamKindOf(kind);
  }

  /// The proxy this route's **stream** is fetched through, or null for direct.
  ///
  /// Resolved once: Settings is unreachable while the player is open, so the
  /// answer cannot change underneath a playing stream, and the Android `open`
  /// payload, the shared preview and the embedded/native mpv surfaces all ask
  /// this same future.
  Future<ProxyEndpoint?>? _streamProxyFuture;
  Future<ProxyEndpoint?> _resolveStreamProxy() =>
      _streamProxyFuture ??= streamProxyEndpointFor(_streamKind).timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          _logPlayback('stream proxy lookup timed out; opening direct');
          return null;
        },
      );

  // ── Per-channel state, which zapping makes mutable ──────────────────────────
  //
  // Everything below used to be read straight off `widget`, which was correct
  // while a route meant exactly one channel. With [PlayerScreen.zap] wired, the
  // channel changes underneath a route that never rebuilds, so each of these
  // reads the controller when there is one and falls back to the widget field
  // otherwise (VOD, catch-up, and any live open with no zap range).

  /// The stream currently playing. Starts as `widget.stream` and is replaced by
  /// each settled zap, so every locator-consuming path (reopen, header options,
  /// the native payloads) follows the channel on screen.
  late StreamInfo _stream = widget.stream;

  LiveZapController? get _zap => widget.zap;

  VodStepSession? get _vodStep => widget.vodStep;

  /// Which of [_vodStep]'s siblings is on screen, and **mutable** where the
  /// session's own `index` is not.
  ///
  /// The session is a value describing the launch; the cursor is route state,
  /// because two presses of Next must move twice rather than resolve the same
  /// neighbour forever. Starts at the session's index and only ever moves to a
  /// neighbour [vodStepIndex] actually returned — never optimistically past a
  /// resolve that failed, which would otherwise skip an episode the user can
  /// still see.
  int? _vodIndex;

  /// The title of the VOD currently on screen, once a step has moved off
  /// [PlayerScreen.title]. A zap gets this from its controller; a VOD session
  /// has no controller to read back, so the route keeps what it played.
  String? _vodTitle;

  String get _title => _vodTitle ?? _zap?.title ?? widget.title;

  /// The VOD sibling the route is *currently* on: the stepped-to item once a
  /// previous/next or an auto-advance has moved [_vodIndex], otherwise the
  /// launch item. Position and learned-duration writes follow it, because a
  /// step changes the item underneath a route whose [PlaybackContext] still
  /// names the one it was launched with.
  MediaItem? get _currentVodItem {
    final session = _vodStep;
    final index = _vodIndex;
    if (session == null || index == null) return null;
    if (index < 0 || index >= session.items.length) return null;
    return session.items[index];
  }

  /// Synopsis shown in the chrome for the VOD title currently playing. Follows
  /// [_currentVodItem] when a step session exists (a previous/next or an
  /// auto-advance changes it), otherwise the launch item. When the item's own
  /// description is empty, an on-demand lookup result (see [_ensureVodDescription])
  /// stands in. Trimmed to null when empty, so the native overlay has one signal.
  String? get _vodDescription {
    if (_isLive) return null;
    final item = _currentVodMedia;
    final own = item?.description?.trim();
    if (own != null && own.isNotEmpty) return own;
    if (item != null) {
      if (_fetchedVodDescriptionId == item.id) {
        final fetched = _fetchedVodDescription?.trim();
        return (fetched == null || fetched.isEmpty) ? null : fetched;
      }
      return null;
    }
    final launch = widget.description?.trim();
    return (launch == null || launch.isEmpty) ? null : launch;
  }

  /// The VOD item the chrome describes: the session's current row when a step
  /// session exists (the launch row, or the stepped-to sibling), else the launch
  /// [PlayerScreen.mediaItem]. The launch row is the richer one — the app wrote
  /// the opened title's details back into the grid snapshot before playback, and
  /// the session was built from that snapshot — so a launched title already has a
  /// synopsis here; only a stepped-to sibling needs [_ensureVodDescription].
  MediaItem? get _currentVodMedia =>
      _isLive ? null : (_currentVodItem ?? widget.mediaItem);

  /// A synopsis resolved on demand for an item the provider gave none for, keyed
  /// by the item id it belongs to ([_fetchedVodDescriptionId]).
  String? _fetchedVodDescription;
  String? _fetchedVodDescriptionId;

  /// Kicks off a one-shot synopsis lookup for the current VOD item when it has
  /// none of its own — the stepped-to sibling of an unenriched listing. Idempotent
  /// per item id, never blocks playback, and re-pushes the control state so the
  /// block appears when the answer lands.
  void _ensureVodDescription() {
    if (_isLive) return;
    final describe = widget.describe;
    final item = _currentVodMedia;
    if (describe == null || item == null) return;
    final own = item.description?.trim();
    if (own != null && own.isNotEmpty) return;
    if (_fetchedVodDescriptionId == item.id) return;
    _fetchedVodDescriptionId = item.id;
    unawaited(
      describe(item)
          .then((text) {
            if (!mounted) return;
            if (_currentVodMedia?.id != item.id) return;
            final trimmed = text?.trim();
            if (trimmed == null || trimmed.isEmpty) return;
            _fetchedVodDescription = trimmed;
            unawaited(_syncNativeControlState());
          })
          .catchError((_) {}),
    );
  }

  String? get _sourceName => _zap?.sourceName ?? widget.sourceName;
  Programme? get _epgNow => _zap != null ? _zap!.epg.now : widget.epgNow;
  Programme? get _epgNext => _zap != null ? _zap!.epg.next : widget.epgNext;
  BufferPreset get _bufferPreset => _zap?.bufferPreset ?? widget.bufferPreset;

  // Live-channel favorite state for the overlay star (embedded path); the
  // Android native overlay tracks its own copy and reports back on close.
  late bool _favorite = widget.zap?.isFavorite ?? widget.favoriteInitial;
  bool get _canFavorite =>
      _isLive && (widget.zap != null || widget.onSetFavorite != null);

  /// Writes an absolute favourite state for the channel **currently playing**
  /// — through the zap controller when one exists, so a star pressed after
  /// three zaps is stored against that channel's own source rather than the
  /// one the route was launched with.
  Future<void> _writeFavorite(bool value) async {
    final zap = _zap;
    if (zap != null) {
      await zap.setFavorite(value);
      return;
    }
    await widget.onSetFavorite?.call(value);
  }

  /// Persists the aspect label that is now in effect: the item's **pin** when
  /// the item has one, otherwise the **device-wide** mode.
  ///
  /// Cycling on a pinned channel moves its pin, not the global mode — the
  /// button has to do something to the picture the viewer is looking at.
  void _persistAspectLabel(String label) {
    if (_aspectPinned) {
      _persistAspectPin(label);
      return;
    }
    final zap = _zap;
    if (zap != null) {
      unawaited(zap.persistAspect(label));
      return;
    }
    widget.onAspectChanged?.call(label);
  }

  /// Persists a pin for the item on screen: through the zap controller for a
  /// live channel (it knows which channel a zap moved to), else the route's own
  /// callback with the current VOD item id.
  void _persistAspectPin(String? label) {
    final zap = _zap;
    if (zap != null) {
      unawaited(zap.persistAspectPin(label));
      return;
    }
    unawaited(widget.onAspectPinned?.call(label, _aspectPinKey));
  }

  // Live-edge sync for the Windows overlay: false once the user pauses live (and
  // falls behind), true again after go-to-live. Greys the LIVE badge + shows the
  // go-to-live button.
  bool _liveSynced = true;
  // Live reconnect watchdog (Windows / embedded media_kit; Android reconnects in
  // its native Activity). Reload the source when a live stream stalls or errors.
  bool _buffering = false;
  /// A live clean EOF seen but not yet acted on — a **level**, not an edge.
  ///
  /// Set by the `completed` listener and cleared only when a reload actually
  /// fires (or when the stream/channel is replaced), so an EOF the
  /// [reconnectMinGapMs] rate limit suppressed is retried by the 1 s poll
  /// instead of being lost. See [shouldReloadStalledLive].
  bool _endedPending = false;
  bool _reconnecting = false;
  int _stalledSinceMs = 0;
  int _lastReconnectMs = 0;
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;
  // Hidden to the tray (boss key / close-to-tray). A live stream is **stopped**
  // rather than paused: a paused live keeps its now-stale buffer, so the resume
  // plays seconds behind the live edge and the picture breaks where the demuxer
  // crosses the old segments. Stopping also releases the provider connection,
  // which is what stops the polling behind a hidden window. VOD keeps the pause
  // (resuming from the same frame is the point there). Every recovery path that
  // could reopen the stream checks this flag and stands down while it is set.
  bool _silenced = false;

  /// Typed channel numbers: **[LiveZapController]'s own entry**, not a second
  /// one.
  ///
  /// The controller is the single authority for the session's channels and for
  /// playback, so the entry that picks the destination has to be its — a private
  /// copy here would have to be handed a catalog and an `onCommitted` that
  /// resolves through the host, which is precisely the host-driven zap path
  /// this architecture dropped. Sharing the object is also what keeps the two
  /// chips from drifting: one [ChannelNumberEntry], one match rule, one commit
  /// delay, and the same `No Data Found` answer.
  ///
  /// It is the *search space* that stays this route's own — the zap range, not
  /// the host's catalog — so a number can never land the player on a channel its
  /// cursor cannot step away from. That is a deliberate difference from the live
  /// list, which jumps within a catalog it is already showing.
  ChannelNumberEntry? get _numberEntry => _zap?.numberEntry;

  /// Whether this route has actually opened a stream yet. `_open`'s adopted
  /// handoff is allowed to skip the fresh open *only on its first run*: the
  /// adopted preview player is in sync with [PlayerScreen]s stream only then.
  /// After a zap (or any Retry) that stream is a different channel and skipping
  /// would silently resume the old one.
  bool _hasOpened = false;

  /// True while a *native* surface owns playback, so [_playbackSurface] renders
  /// a bare black fill instead of the embedded media_kit surface.
  ///
  /// Starts true on Windows (which always opens on its native HWND), **on
  /// Android**, and **on iOS when [_usesIosAvPlayer]** (the presented
  /// `IptvsPlayerViewController` owns playback exactly the way the Android
  /// Activity does): `MainActivity` answers the `open` call `true` unconditionally —
  /// engine selection, including the mpv fallback, happens inside
  /// `HdrPlayerActivity` — so the Dart embedded path is only ever reached when
  /// the *channel* itself fails (`MissingPluginException`, the 10s timeout, a
  /// `PlatformException`). Starting true means the happy path never builds a
  /// [VideoController] or a `Video` widget tree at all. The fallback branch in
  /// [_open] sets it back to false (and calls [_ensureEmbeddedController]) so
  /// the embedded path still works when the native launch really did fail.
  late bool _nativePlaybackLaunched =
      _usesWindowsNativeSurface ||
      Platform.isAndroid ||
      (Platform.isIOS && _usesIosAvPlayer);
  // Android adopted-handoff: set once the native launch failed and the
  // embedded fallback is taking over (ends the transparent handoff window).
  bool _nativeLaunchFailed = false;
  bool _isNativeFullscreen = false;
  bool _nativeControlsVisible = true;
  bool _nativeTeardownScheduled = false;
  bool _loggedActiveVo = false;
  bool _loggedHwdec = false;
  String? _lastVideoParamsLog;
  // A black mask over the embedded video during a live zap. The previous
  // stream's last frame lingers in media_kit's texture across
  // stop → resolve → open, so without this the old channel flashes back for
  // about a second after the black screen, then gives way to the new picture.
  // Raised in [_zapStopCurrent] and lowered once the *new* stream's decoder
  // reports a pixel format (the point frames start flowing), plus a small grace
  // so the first new frame has actually replaced the stale one.
  bool _zapBlackout = false;
  Timer? _zapBlackoutTimer;
  // HDR10+ detection (Windows/mpv). mpv has no clean "has HDR10+" flag, so we
  // infer it from the ST2094-40 scene dynamic-metadata sub-properties — which are
  // zero for plain HDR10 and, unlike max-pq-y, aren't synthesised by
  // `hdr-compute-peak`. Conservative: stays false (→ "HDR10 · PQ") on any
  // absence/error, only flips true once a PQ stream clearly carries scene metadata.
  bool _hdr10Plus = false;
  bool _probingHdr10Plus = false;
  DateTime? _ignoreNativeInputUntil;
  int? _windowsNativeSurface;
  // VOD resume plumbing (null when untracked / live).
  Timer? _positionPersistTimer;
  Duration? _pendingEmbeddedResume;

  /// The learned run-length has been written back for this route; see
  /// [_recordLearnedMediaDuration].
  bool _mediaDurationRecorded = false;

  /// Index into [kAspectModes]: the user's stored choice if they have one,
  /// otherwise [defaultAspectModeIndex] — Fill on a television, Fit on a
  /// desktop, and on a handset whatever the window's shape asks for (so
  /// portrait opens Fit rather than on a sliver of the frame), for the reasons
  /// documented there.
  ///
  /// Resolved with no `container`, so the default reads the host window — which
  /// is what this fullscreen route fills.
  ///
  /// The native surface's initial `panscan` is derived from this same index
  /// rather than hardcoded, so the overlay's chip can never name a mode the
  /// picture isn't in.
  late int _aspectModeIndex = resolveAspectModeIndex(widget.initialAspectLabel);

  /// Whether the framing in effect is this item's own pin rather than the
  /// device-wide mode. Cycling while pinned moves the **pin** (the picture must
  /// respond to the button); the menu's "Use global" drops it.
  late bool _aspectPinned = widget.initialAspectPinned;

  /// The id the current item's aspect pin belongs to: null for live (the zap
  /// controller resolves the channel), else the sibling now on screen.
  String? get _aspectPinKey =>
      _isLive ? null : (_currentVodItem ?? widget.mediaItem)?.id;

  static const List<double> _speedOptions = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];

  // Whether playback is *currently* on the native HWND surface. Starts from the
  // initial SDR/HDR decision (`preferWindowsEmbedded`) but flips true when an
  // SDR-adopted embedded stream turns out HDR and escalates
  // (`_maybeEscalateWindowsNative`), so the runtime gates below track the actual
  // surface rather than the initial choice. `late` so it can read `widget`.
  late bool _windowsNativeActive =
      Platform.isWindows && !widget.preferWindowsEmbedded;
  // Windows embedded→native escalation guards (one-shot, re-entry-blocked),
  // mirroring the Linux `_linuxEscalated`/`_linuxEscalating` pair.
  bool _windowsEscalated = false;
  bool _windowsEscalating = false;
  bool get _usesWindowsNativeSurface => _windowsNativeActive;
  bool get _usesLinuxNativeSurface => Platform.isLinux;

  /// True when a *separate* engine owns playback and the media_kit [_player]
  /// sits idle: the Linux native mpv process, the Android native HDR Activity,
  /// the iOS presented AVPlayer controller. Events from `_player` then describe
  /// a stopped engine rather than the stream, and playback state (position,
  /// resume point) must come from — or be handed to — that engine instead.
  ///
  /// **Windows is deliberately excluded even while `_nativePlaybackLaunched` is
  /// true.** Its native HWND surface is this same `_player` presenting through a
  /// `vo` swap, so `_player` is the authority there. Testing
  /// `_nativePlaybackLaunched` directly is the recurring bug — it starts `true`
  /// on Windows for every non-preview open — so prefer this getter for any
  /// "does this player own playback?" question.
  bool get _separateEngineOwnsPlayback =>
      _linuxNativeSession != null ||
      ((Platform.isAndroid || Platform.isIOS) && _nativePlaybackLaunched);

  /// True where [PlayerVideoSurface] builds the app's own
  /// [EmbeddedPlayerControls] — mirrors the platform test in its `build`.
  ///
  /// Gates the overlay-specific key bindings (mute/info/favorite/volume). It
  /// matters most for what it **excludes**: Android's embedded path is
  /// media_kit's stock Material controls, whose buttons are focus targets that
  /// a TV D-pad walks with Up/Down — binding those arrows here would swallow
  /// the traversal and strand the user on that fallback surface.
  bool get _usesSharedEmbeddedOverlay =>
      Platform.isLinux || Platform.isWindows || Platform.isIOS;
  LinuxNativeSession? _linuxNativeSession;
  StreamSubscription<String>? _linuxNativeControlSub;
  StreamSubscription<LinuxNativePlaybackSignal>? _linuxNativePlaybackSub;
  bool _linuxNativeClosing = false;

  /// True once the native mpv reported its first file-loaded/playback-restart
  /// for the current session — gates the preview→native handoff blackout and
  /// keeps initial buffering out of the stall watchdog.
  bool _linuxNativeStarted = false;

  /// One-shot guard for the Linux embedded→native escalation: once the
  /// embedded player reports a PQ/HLG source on Wayland we escalate to native
  /// mpv exactly once and never re-escalate or de-escalate (see
  /// `_maybeEscalateLinuxNative`). `_linuxEscalating` blocks re-entry while the
  /// (async) escalation is mid-flight.
  bool _linuxEscalated = false;
  bool _linuxEscalating = false;

  /// Android adopted-handoff window: this route (pushed non-opaque by the
  /// caller) stays fully transparent so the channel list — including the
  /// preview's frozen last frame — remains visible until the native Activity's
  /// first frame covers it. No black flash in between. Ends if the native
  /// launch fails and the embedded fallback needs a real surface.
  bool get _transparentHandoff =>
      Platform.isAndroid && widget.adoptNativePreview && !_nativeLaunchFailed;

  @override
  void initState() {
    super.initState();
    _vodIndex = widget.vodStep?.index;
    // Both native-player platforms call back over this channel: Windows sends
    // input/control/closed events for its GDI overlay; Android sends `nativeClosed`
    // when its native Activity finishes. Without the Android handler, backing out
    // of the native player leaves this route stranded on the black overlay until a
    // second Back press — register it so `nativeClosed` pops us straight to the list.
    // iOS shares the same channel: the presented IptvsPlayerViewController
    // sends `nativeClosed` on dismiss, `nativePlayback`/`engineFailed` when
    // AVPlayer can't play the container, and *calls in* for `resolveAgain`.
    if (Platform.isWindows || Platform.isAndroid || Platform.isIOS) {
      _hdrToken = _hdrOwner.claim(_handleNativeHdrMethodCall);
    }
    // Only iOS needs lifecycle awareness here, for the deferred engineFailed
    // fallback (see [_handleIosEngineFailed]): reopening libmpv while the app
    // is backgrounded behind a PiP window would burn a provider connection with
    // nothing on screen. Registering unconditionally would add a no-op observer
    // on every platform, so gate it. This is deliberately only *one* of the
    // deferral's wake paths — see [decideIosFallbackAction] — because whether
    // iOS delivers a Flutter lifecycle transition around an `.overFullScreen`
    // presentation or a PiP entry is not knowable from this repo.
    if (Platform.isIOS) {
      WidgetsBinding.instance.addObserver(this);
      _lifecycleObserverRegistered = true;
    }
    // The boss key / hide-to-tray signal: the Windows runner raises this when
    // the window hides, because the `hidden` lifecycle it would otherwise ride
    // never fires for a `SW_HIDE`. Unconditional — pausing on this is a no-op
    // when nothing is playing.
    silenceRequest.addListener(_onSilenceRequested);
    resumeRequest.addListener(_onResumeRequested);

    // Show errors once as an overlay rather than a stream of snackbars. On a live
    // stream, auto-reconnect instead of surfacing a terminal error.
    _subs.add(
      _player.stream.error.listen((message) {
        _logPlayback('error ${_redactPlayback(message)}');
        if (!mounted) return;
        if (_isLive) {
          if (_silenced) return;
          _reconnectLive(force: true, kind: 'error');
        } else {
          // Redacted: media_kit's error text embeds the stream URL, which carries
          // provider credentials in its path — the message is shown on screen and
          // pushed to the native error panel.
          setState(() => _error = _redactPlayback(message));
          // Clear the native "Loading…" pill: a failed open is not loading.
          unawaited(_syncNativeControlState());
        }
      }),
    );
    // Track buffering for the live reconnect watchdog.
    _subs.add(
      _player.stream.buffering.listen((value) {
        if (value == _buffering) return;
        _buffering = value;
        // Drives the Windows GDI overlay's "Loading…" pill. A no-op elsewhere —
        // `_syncNativeControlState` is gated by `_drivesNativeControlState`.
        unawaited(_syncNativeControlState());
      }),
    );
    // Clean server-side EOF (mpv eof-reached → completed=true, buffering=false)
    // is invisible to the buffering-gated watchdog above — treat it as a live
    // drop, like the Linux-native end-file signal. App-initiated stop() emits
    // completed=false, so teardown and the native handoff never trip this.
    _subs.add(
      _player.stream.completed.listen((completed) {
        if (!mounted) return;
        // Only suppress when a *separate* engine plays and this `_player` is
        // idle: the Linux native mpv process, or the Android native Activity.
        // The Windows native HWND path still plays through this same `_player`
        // (mpv presents via a `vo` swap), so `_nativePlaybackLaunched` being
        // true there must NOT suppress the reconnect — its `completed` is a real
        // live EOF and `_reconnectLive` reopens `_player` on the HWND surface.
        // iOS's AVPlayer *is* a separate engine (a presented view controller,
        // like Android's Activity), so it suppresses like Android: this
        // `_player` is idle and its `completed` describes nothing.
        final shouldReconnect = shouldReconnectOnCompleted(
          completed: completed,
          isLive: _isLive,
          nativeSessionActive: _separateEngineOwnsPlayback,
        );
        if (shouldReconnect) {
          if (_silenced) return;
          // A *level*, not just this edge: if the rate limit suppresses the
          // reconnect below, `_pollLiveReconnect` retries it rather than
          // losing the EOF forever (see [shouldReloadStalledLive]).
          _endedPending = true;
          _logPlayback('live stream completed (clean EOF) — reconnecting');
          _reconnectLive(force: true, kind: 'ended');
          return;
        }
        // `completed=false` is the player leaving EOF (a reopen, or an
        // app-initiated stop): whatever the pending EOF was waiting to retry
        // no longer describes the stream.
        if (!completed) _endedPending = false;
        if (_isLive) return;
        // Only a genuine EOF advances — `completed` also drops back to false
        // when a stream opens or resets, and treating that as an end would mark
        // the item just opened as watched and advance off it.
        if (!completed) return;
        unawaited(_handleVodCompletion());
      }),
    );
    if (_isLive) {
      _reconnectTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _pollLiveReconnect(),
      );
      ResourceCounters.incReconnectTimers();
    }
    // VOD resume: persist the position periodically (plus on dispose and via
    // the native player's nativeClosed payload), so a crash mid-film loses at
    // most half a minute.
    if (widget.playback != null && !_isLive) {
      _positionPersistTimer = Timer.periodic(
        const Duration(seconds: 30),
        (_) => _persistPlaybackPosition(),
      );
      final resume = widget.playback!.resumeFrom;
      if (resume != null && resume > Duration.zero) {
        _pendingEmbeddedResume = resume;
      } else {
        final pendingResume = widget.playback!.pendingResume;
        if (pendingResume != null) {
          unawaited(_applyPendingResume(pendingResume));
        }
      }
    }
    // Embedded resume: seek once the duration is known (a cold seek right
    // after open can land before the demuxer is ready). This covers the
    // **Windows native HWND surface** too — it is this same `_player` — which
    // is why the guard is [_separateEngineOwnsPlayback] and not
    // `_nativePlaybackLaunched` (see [shouldApplyEmbeddedResume]).
    _subs.add(
      _player.stream.duration.listen((duration) {
        final resume = _pendingEmbeddedResume;
        if (resume == null) return;
        final separateEngine = _separateEngineOwnsPlayback;
        if (!shouldApplyEmbeddedResume(
          pendingResume: resume,
          duration: duration,
          nativeSessionActive: separateEngine,
        )) {
          // Settle the resume only once this engine has really decided: a
          // zero duration means "not known yet", and a separate engine means
          // this `_player` may still take over as the embedded fallback.
          if (duration > Duration.zero && !separateEngine) {
            _pendingEmbeddedResume = null;
          }
          return;
        }
        _pendingEmbeddedResume = null;
        _logPlayback('resume seek to ${resume.inSeconds}s');
        unawaited(_player.seek(resume));
      }),
    );
    _subs.add(
      _player.stream.log.listen((entry) {
        if (entry.level != 'warn' && entry.level != 'error') return;
        // ffmpeg-prefixed lines (UDTA/timescale demux noise, alternating
        // `hevc: Could not find ref with POC …` / `Error constructing the frame
        // RPS` decode complaints) are non-fatal diagnostics, amplified by the
        // shared libav av_log callback relaying the native engine's software
        // decode out through media_kit's log stream. Drop them at both warn and
        // error level — genuine fatal playback failures arrive on stream.error,
        // not here. Keep non-ffmpeg warnings/errors.
        if (entry.prefix.contains('ffmpeg')) return;
        _logPlaybackDeduped('${entry.level} ${entry.prefix}: ${entry.text}');
      }),
    );
    _subs.add(
      _player.stream.audioParams.listen((params) {
        _logPlayback(
          'audio format=${params.format} channels=${params.channels} '
          'rate=${params.sampleRate}',
        );
      }),
    );
    _subs.add(
      _player.stream.track.listen((track) {
        _logPlayback(
          'selected tracks video=${_trackSummary(track.video)} '
          'audio=${_trackSummary(track.audio)}',
        );
        _syncNativeControlState();
      }),
    );
    _subs.add(
      _player.stream.tracks.listen((tracks) {
        final audio = tracks.audio
            .where((track) => track.id != 'auto' && track.id != 'no')
            .map(_trackSummary)
            .join('; ');
        final video = tracks.video
            .where((track) => track.id != 'auto' && track.id != 'no')
            .map(_trackSummary)
            .join('; ');
        final subtitles = tracks.subtitle
            .where((track) => track.id != 'auto' && track.id != 'no')
            .map(_trackSummary)
            .join('; ');
        _logPlayback(
          'available tracks video=[${video.isEmpty ? 'none' : video}] '
          'audio=[${audio.isEmpty ? 'none' : audio}] '
          'subtitles=[${subtitles.isEmpty ? 'none' : subtitles}] '
          'externalSubtitles=${_stream.subtitles.length}',
        );
        _syncNativeControlState();
      }),
    );
    _subs.add(
      _player.stream.videoParams.listen((params) {
        // mpv re-emits identical video-params repeatedly; only log on change so
        // the exportable diagnostics log stays readable.
        final line =
            'video format=${params.hwPixelformat ?? params.pixelformat} '
            'w=${params.w} h=${params.h} display=${params.dw}x${params.dh} '
            'primaries=${params.primaries} gamma=${params.gamma} '
            'sigPeak=${params.sigPeak} matrix=${params.colormatrix} '
            'levels=${params.colorlevels}';
        if (line != _lastVideoParamsLog) {
          _lastVideoParamsLog = line;
          _logPlayback(line);
        }
        // A zap's black mask comes off only once the new decoder is producing
        // frames (a pixel format with real dimensions), never on the "null
        // format / w,h known" event that arrives before the first frame.
        if (_zapBlackout &&
            (params.hwPixelformat ?? params.pixelformat) != null &&
            (params.w ?? 0) > 0 &&
            (params.h ?? 0) > 0) {
          _endZapBlackout();
        }
        unawaited(_logActiveVideoOutput());
        unawaited(_probeHdr10Plus(params));
        unawaited(_maybeEscalateLinuxNative(params));
        unawaited(_maybeEscalateWindowsNative(params));
      }),
    );
    // Clear the error overlay once playback actually starts.
    _subs.add(
      _player.stream.playing.listen((playing) {
        if (playing && _error != null && mounted) setState(() => _error = null);
        _syncNativeControlState();
      }),
    );
    // Continuous streams (position ticks several times a second, duration/
    // volume piggyback on them) go through the throttle — shipping the full
    // control-state map over the MethodChannel per tick is pure churn while
    // the overlay is hidden, and 2 Hz is plenty for a visible scrubber.
    // Discrete events (track change, play/pause, user commands) keep calling
    // _syncNativeControlState directly so the overlay never lags input.
    _subs.add(_player.stream.position.listen((_) => _requestControlSync()));
    _subs.add(_player.stream.duration.listen((_) => _requestControlSync()));
    _subs.add(_player.stream.volume.listen((_) => _requestControlSync()));

    _wireZapController();

    _open();
  }

  /// Applies a resume position whose lookup missed the launch-path timeout.
  /// Only the shared `_player` (embedded and the Windows native HWND) can be
  /// seeked after `open`; a separate native engine (Android/iOS) already
  /// launched with `resumeMs = 0` and cannot be retargeted from here.
  Future<void> _applyPendingResume(Future<PlaybackPosition?> lookup) async {
    PlaybackPosition? saved;
    try {
      saved = await lookup;
    } catch (error) {
      _logPlayback('late resume lookup failed: ${error.runtimeType}');
      return;
    }
    if (!mounted || _isLive || saved == null) return;
    final position = saved.position;
    if (position <= Duration.zero) return;
    if (_separateEngineOwnsPlayback) return;
    if (_player.state.duration > Duration.zero) {
      _logPlayback('late resume seek to ${position.inSeconds}s');
      await _player.seek(position);
    } else {
      _pendingEmbeddedResume = position;
    }
  }

  // ── Live zapping ───────────────────────────────────────────────────────────

  /// Hands the zap controller the two things only this route can do — stop the
  /// current stream and play the next one on the surface already in use — and
  /// subscribes to its cursor so the banner/overlay follow a held key
  /// immediately, well before the settled channel is resolved.
  void _wireZapController() {
    final zap = _zap;
    if (zap == null) return;
    zap.onStopCurrent = _zapStopCurrent;
    zap.onPlay = _zapPlay;
    // The one thing the quick list asks the *route* to do: end the live
    // session so the channel list can open catch-up, which is VOD-shaped and
    // deliberately never played in place (see
    // [LiveZapController.pendingCatchup]).
    zap.onExitRequested = _back;
    zap.addListener(_onZapChanged);
    // The auto-switch countdown is a **second, separate** subscription, and the
    // separation is the whole point: it repaints the chip and re-pushes the
    // banner payload (the natives print the count from it), but it must never
    // touch `_zapBannerAtMs`. That stamp is what the overlays key their 3 s
    // banner auto-hide on, so routing the one-per-second tick through
    // `_onZapChanged` would hold the zap banner open for as long as the mode
    // was on — the countdown would keep the very banner it sits next to alive
    // forever. This is why `AutoSwitch` is its own notifier rather than a field
    // of the zap controller; the two must not share an update path.
    zap.autoSwitch.addListener(_onAutoSwitchChanged);
    unawaited(_pushZapModes());
  }

  /// The countdown moved. Repaint, and tell the natives — nothing else.
  void _onAutoSwitchChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_pushZapModes());
    unawaited(_pushZapBanner());
    unawaited(_pushQuickList());
  }

  /// When the zap controller last notified, in epoch milliseconds.
  ///
  /// Only the Linux native overlay reads it (through the `zap` block of the
  /// `iptvs-state` push): it keys the banner's 3 s auto-hide, so each press
  /// restarts the countdown while an unrelated state push — an aspect cycle,
  /// the reconnect chip — carries the same stamp and leaves the banner alone.
  /// Kotlin's `PlayerUiState.zapBannerAtMs` is the same value on the same job.
  /// 0 means "no zap has happened yet", which the overlay must not draw.
  int _zapBannerAtMs = 0;

  void _onZapChanged() {
    if (!mounted) return;
    // The embedded overlay reads title / EPG / favourite / aspect through the
    // accessors above, so a rebuild is how it follows the cursor.
    setState(() {});
    _zapBannerAtMs = DateTime.now().millisecondsSinceEpoch;
    unawaited(_pushZapModes());
    unawaited(_pushZapBanner());
    unawaited(_pushQuickList());
  }

  /// The cursor's banner, as the Linux native overlay's `iptvs-state` push
  /// carries it. Null when this route has no zap session, which is what keeps
  /// a non-zapping session's pushes byte-identical to before.
  Map<String, Object?>? _zapOverlayPayload() {
    final zap = _zap;
    if (zap == null) return null;
    return <String, Object?>{...zap.bannerPayload(), 'atMs': _zapBannerAtMs};
  }

  /// The quick list as the Linux native overlay's `iptvs-state` push carries
  /// it — a **sibling** of the `zap` block, not a field inside it, because
  /// the two describe different things (the banner is the cursor's channel,
  /// the quick list is a browsable list that may be showing a different
  /// source's categories entirely) and they carry colliding key names.
  ///
  /// Null when this route has no zap session; a closed list is pushed as
  /// `{open: false, …}` so the Lua side always has something to tear down
  /// with rather than having to treat "absent" as "close".
  Map<String, Object?>? _quickListOverlayPayload() => _zap?.quickListPayload();

  /// The shared Flutter overlay's quick list, or null off any route that
  /// doesn't zap. The overlay draws it itself from this pure value object —
  /// the exact arrangement [ZapBannerState] already uses, for the same
  /// libmpv-free-testability reason.
  ZapQuickListState? _quickListState() {
    final zap = _zap;
    if (zap == null || !_isLive) return null;
    return zap.quickList;
  }

  /// Pushes the quick list to a native surface that draws its own chrome.
  /// Same transport, tolerance and Linux special case as [_pushZapBanner].
  Future<void> _pushQuickList() async {
    final zap = _zap;
    if (zap == null) return;
    if (_linuxNativeSession != null) {
      // Already carried by the `iptvs-state` push [_pushZapBanner] sent.
      return;
    }
    if (!(_separateEngineOwnsPlayback || _usesWindowsNativeSurface)) return;
    try {
      await _nativeHdrPlayer.invokeMethod<void>(
        'setQuickList',
        zap.quickListPayload(),
      );
    } on MissingPluginException {
      // Native half not implemented on this platform/build — expected until
      // the Kotlin/C++ renderers land against this payload.
    } catch (error) {
      _logPlayback('zap quick list push failed: ${_redactPlayback('$error')}');
    }
  }

  /// The Phase 3 counterpart of [_pushZapBanner] for the shared Flutter
  /// overlay (Linux, and the Windows SDR preview→fullscreen surface): builds
  /// [ZapBannerState] from the same cursor snapshot, rather than pushing a
  /// wire payload to a native surface. Null off any route that doesn't zap —
  /// VOD, catch-up, and a live open with no zap range all carry no banner.
  ZapBannerState? _zapBannerState() {
    final zap = _zap;
    if (zap == null || !_isLive) return null;
    final entry = zap.current;
    final guide = zap.cursorEpg;
    return ZapBannerState(
      revision: zap.bannerRevision,
      channelNumber: entry.number,
      channelName: entry.name,
      logoUrl: entry.channel.logo,
      digits: zap.digitBuffer,
      message: zap.message,
      position: zap.index + 1,
      total: zap.entries.length,
      epgNow: guide.now,
      epgNext: guide.next,
      // Printed by `autoSwitchChipLabel`, and deliberately its own field: the
      // banner's `revision` is what restarts the hide timer, so a per-second
      // countdown could not travel in it. The chip is drawn in a layer that
      // does not hide, so the mode stays answerable with the chrome gone.
      autoSwitchLabel: zap.autoSwitch.enabled
          ? autoSwitchChipLabel(
              zap.autoSwitch,
              l10n: AppLocalizations.of(context),
            )
          : null,
      random: zap.random,
    );
  }

  /// Pushes the cursor's presentation to a native surface that draws its own
  /// chrome. Fire-and-forget and failure-tolerant: until the Kotlin/C++ halves
  /// land (Phase 2/4) this method simply isn't implemented natively, and a
  /// banner that doesn't draw must never break playback.
  /// Pushes the live zap modes to a native overlay that draws its own state:
  /// Android's two toggle buttons (random, auto-switch) and the pace menu a long
  /// press opens. Separate from [setZapBanner] so the chrome updates without
  /// showing the banner, and re-sent whenever the countdown ticks or a mode
  /// changes, because a native control that keeps its own copy is a second
  /// source of truth.
  Future<void> _pushZapModes() async {
    final zap = _zap;
    if (zap == null) return;
    if (!(_separateEngineOwnsPlayback || _usesWindowsNativeSurface)) return;
    try {
      await _nativeHdrPlayer.invokeMethod<void>('setZapModes', {
        'random': zap.random,
        'autoSwitch': zap.autoSwitch.enabled,
        // The pace and the ladder it came from: the native chrome draws a
        // long-press menu with a checkmark on the current value, and the
        // ladder lives in Dart (`ChannelDwell.values`), so the two cannot
        // drift into disagreeing about what "10 s" means.
        'dwellSeconds': zap.dwellSeconds,
        'dwellOptions': [
          for (final dwell in ChannelDwell.values) dwell.seconds,
        ],
      });
    } on MissingPluginException {
      // Older native build: no menu state to update.
    } catch (error) {
      _logPlayback('zap modes push failed: ${_redactPlayback('$error')}');
    }
  }

  Future<void> _pushZapBanner() async {
    final zap = _zap;
    if (zap == null) return;
    // Linux's native surface draws its chrome in mpv's own OSD, not through a
    // method channel: its banner rides the `iptvs-state` push the Lua overlay
    // already parses. Checked first because `_separateEngineOwnsPlayback` is
    // true there too, and `setZapBanner` has no Linux native half to reach.
    if (_linuxNativeSession != null) {
      await _pushLinuxOverlayState();
      return;
    }
    if (!(_separateEngineOwnsPlayback || _usesWindowsNativeSurface)) return;
    try {
      await _nativeHdrPlayer.invokeMethod<void>('setZapBanner', {
        ...zap.bannerPayload(),
        // The overlay keys its 3 s auto-hide on this stamp. Unrelated pushes
        // (the auto-switch countdown ticks once a second) repeat the same
        // value, so they refresh the banner without restarting its timer -
        // otherwise the channel name sat over the picture forever.
        'atMs': _zapBannerAtMs,
      });
    } on MissingPluginException {
      // Native half not implemented on this platform/build — expected.
    } catch (error) {
      _logPlayback('zap banner push failed: ${_redactPlayback('$error')}');
    }
  }

  /// Frees the provider connection before the next channel is resolved.
  ///
  /// Single-connection accounts refuse a second `create_link` while the first
  /// stream is still open, so this is not an optimisation. The engines that
  /// own playback out of process stop as part of applying the new locator
  /// (`zapTo` on Android/iOS, `loadfile … replace` on Linux native), so only
  /// the surfaces this `_player` actually drives stop here.
  Future<void> _zapStopCurrent() async {
    if (_separateEngineOwnsPlayback) return;
    _beginZapBlackout();
    try {
      await _player.stop();
    } catch (error) {
      _logPlayback('zap stop failed: ${_redactPlayback('$error')}');
    }
  }

  /// Cover the embedded video with black while a zap is in flight (see
  /// [_zapBlackout]).
  void _beginZapBlackout() {
    _zapBlackoutTimer?.cancel();
    _zapBlackoutTimer = null;
    if (!mounted || _zapBlackout) return;
    setState(() => _zapBlackout = true);
  }

  /// Lower the mask once the new stream's decoder reports a pixel format, with a
  /// short grace so the first new frame has replaced the stale one. Called from
  /// the `videoParams` listener.
  void _endZapBlackout() {
    if (!_zapBlackout || _zapBlackoutTimer != null) return;
    _zapBlackoutTimer = Timer(const Duration(milliseconds: 150), () {
      _zapBlackoutTimer = null;
      if (!mounted || !_zapBlackout) return;
      setState(() => _zapBlackout = false);
    });
  }

  /// Applies a settled zap on the surface already in use.
  ///
  /// **The surface never changes on a zap** (docs/player.md "Live zapping"):
  /// there is no de-escalation path anywhere, and building one would mean
  /// killing an mpv process (Linux) or tearing down an HWND (Windows) every
  /// time the user crossed an HDR/SDR boundary. What *is* re-armed is the
  /// one-shot embedded→native escalation, so a newly zapped-to HDR channel on
  /// an embedded surface still gets its single chance at a real HDR surface.
  Future<void> _zapPlay(StreamInfo stream, ZapEntry entry) async {
    if (!mounted) return;
    _stream = stream;
    _logPlayback(
      'zap play source=${entry.sourceName} channel=${entry.name} '
      'id=${entry.channelId}',
    );
    _favorite = _zap?.isFavorite ?? _favorite;
    _aspectModeIndex = resolveAspectModeIndex(_zap?.aspectLabel);
    _aspectPinned = _zap?.aspectPinned ?? false;
    // Live-only, unlike a VOD step: `media_kit`'s `completed` handling and the
    // reconnect banner are properties of a live stream, and there is no VOD
    // equivalent to reset.
    _liveSynced = true;
    if (_reconnecting) {
      _reconnecting = false;
      _onReconnectingChanged();
    }

    // The surface swap itself is shared with the VOD step - see
    // [_reopenOnCurrentSurface].
    await _reopenOnCurrentSurface(stream, entry.name, entry: entry);
    if (!mounted) return;
    await _pushZapBanner();
  }

  /// The outbound half of the zap wire contract for an engine that owns
  /// playback out of process. Carries the new locator *and* everything the
  /// native overlay presents, because a zap changes all of it at once.
  ///
  /// Never logged: the payload holds a provider locator and its headers.
  Future<void> _invokeNativeZapTo(StreamInfo stream, ZapEntry entry) async {
    try {
      await _nativeHdrPlayer.invokeMethod<Map<Object?, Object?>>('zapTo', {
        'url': stream.url,
        'headers': stream.headers,
        'title': entry.name,
        'sourceName': entry.sourceName,
        if (entry.number != null) 'channelNumber': entry.number,
        'channelName': entry.name,
        if (entry.channel.logo != null) 'logoUrl': entry.channel.logo,
        'isLive': true,
        'bufferPreset': _bufferPreset.storageName,
        'aspect': kAspectModes[_aspectModeIndex].label,
        'aspectPinned': _aspectPinned,
        'globalAspect': playerAspectLabel.value ?? '',
        'canFavorite': _canFavorite,
        'isFavorite': _favorite,
        ..._epgPayload(),
      });
    } on MissingPluginException {
      // Phase 2 hasn't landed on this platform yet: the native engine keeps
      // playing the previous channel rather than the app crashing. Logged so a
      // report of "the banner moves but the picture doesn't" is readable.
      _logPlayback('zap unsupported by native player (zapTo not implemented)');
    } catch (error) {
      _logPlayback('zap apply failed: ${_redactPlayback('$error')}');
    }
  }

  /// Swaps the URL on Android's Activity for a **VOD step**, where there is no
  /// `ZapEntry` (no channel fields: title/EPG/favorite all belong to the old
  /// concept). The native `applyZap` only needs the locator and presentation,
  /// so the same `zapTo` method carries both a live zap and a film step.
  Future<void> _invokeNativeReload(
    StreamInfo stream,
    String title, {
    Duration? resume,
    Duration? duration,
  }) async {
    try {
      await _nativeHdrPlayer.invokeMethod<Map<Object?, Object?>>('zapTo', {
        'url': stream.url,
        'headers': stream.headers,
        'title': title,
        'sourceName': _sourceName,
        'isLive': stream.isLive,
        'bufferPreset': _bufferPreset.storageName,
        'aspect': kAspectModes[_aspectModeIndex].label,
        'aspectPinned': _aspectPinned,
        'globalAspect': playerAspectLabel.value ?? '',
        'canFavorite': false,
        'isFavorite': false,
        // The step landed on a title with a saved position: the Activity seeks
        // there once the new stream loads, exactly like launching it from the
        // list does through `EXTRA_RESUME_MS`. Dropping it here made every
        // step-to-next/previous start from 0:00 on Android. 0 = from the top.
        'resumeMs': resume?.inMilliseconds ?? 0,
        // ...and the length that row carries, so the scrubber shows a total
        // before the new stream reports one.
        'durationMs': duration?.inMilliseconds ?? 0,
      });
    } on MissingPluginException {
      _logPlayback('vod step unsupported by native player (zapTo missing)');
    } catch (error) {
      _logPlayback('vod step apply failed: ${_redactPlayback('$error')}');
    }
  }

  /// Routes one command from the shared zap vocabulary, whichever surface it
  /// came from. Returns whether the controller consumed it.
  bool _handleZapCommand(ZapCommand command) {
    // VOD has no `LiveZapController` behind it, but the step pair speaks the
    // **same** vocabulary - `channelUp`/`channelDown` are Next/Previous - and
    // every surface that draws its own overlay sends those two commands rather
    // than knowing whether the route is live. Diverting here is what makes the
    // Windows GDI buttons work on VOD without that surface learning a second
    // command, and it is the only place that knows about the split at all.
    //
    // Gated on a session *and* `!_isLive`, both deliberate: with no session the
    // command falls through to the guard below and is still declined, so this
    // cannot turn a dead key into a silently swallowed one; and live is left
    // exactly as it was, so the branch below can still call back in without
    // recursing.
    if (_vodStep != null &&
        !_isLive &&
        (command.kind == ZapCommandKind.channelUp ||
            command.kind == ZapCommandKind.channelDown)) {
      if (command.kind == ZapCommandKind.channelUp) {
        _stepNextEntry();
      } else {
        _stepPreviousEntry();
      }
      return true;
    }
    final zap = _zap;
    if (zap == null || !_isLive) return false;
    if (command.kind == ZapCommandKind.favorite) {
      // The native overlay owns its own star and reports the new state; this
      // side has to follow it, or the *next* `zapTo` payload would push a
      // stale `isFavorite` back and undo the toggle on the surface that made
      // it. (The close-time `RESULT_FAVORITE` is the other, idempotent half.)
      final value = command.value == 1;
      if (_favorite != value && mounted) setState(() => _favorite = value);
    }
    return zap.handleCommand(command);
  }

  /// Whether the **arrow** keys currently belong to zapping on this surface.
  ///
  /// Deliberately narrower than the other zap keys: digits, page and channel
  /// keys are unambiguous, while arrows are also how a visible overlay is
  /// navigated. Evaluated at press time, never at build time — the chrome's
  /// visibility changes without rebuilding this widget.
  ///
  /// Excluded on purpose: the Windows native HWND surface (its GDI overlay
  /// owns its own keyboard ring), any out-of-process engine (its own surface
  /// has the focus), and Android's embedded fallback, whose stock media_kit
  /// controls are focus targets a TV D-pad walks with Up/Down — binding the
  /// arrows there would strand the user on that surface.
  bool get _zapArrowKeysActive {
    if (_zap == null || !_isLive) return false;
    if (!_usesSharedEmbeddedOverlay) return false;
    if (_usesWindowsNativeSurface || _separateEngineOwnsPlayback) return false;
    // **Before** the chrome check, and this ordering is the whole point: an open
    // list claims the arrows on screen even while the chrome is up, and the
    // chrome can come back *underneath* it. A mouse hover reveals it (the
    // reveal handler is what the pointer on the video triggers), and once
    // `chromeVisible` is true the arrows below fall through to the ordinary
    // fallback — Up/Down to volume, Left/Right to nothing on a live stream — so
    // the panel on screen answered volume instead of the cursor. The native
    // key ring already orders it this way (`zap_key_policy.h` checks
    // `quick_list_open` before `controls_visible`); this is that rule, second
    // implementation.
    if (_zapListOpen) return true;
    return !(_embeddedSurfaceKey.currentState?.chromeVisible ?? false);
  }

  /// Whether the unambiguous zap keys (digits, PageUp/Down, CHANNEL_UP/DOWN,
  /// LAST_CHANNEL) are live — the same surfaces, but regardless of chrome.
  bool get _zapDirectKeysActive {
    if (_zap == null || !_isLive) return false;
    if (!_usesSharedEmbeddedOverlay) return false;
    return !(_usesWindowsNativeSurface || _separateEngineOwnsPlayback);
  }

  /// Whether the in-player quick list is on screen. While it is, the arrows
  /// belong to **it** rather than to channel up/down — the list is the thing
  /// the user is looking at, and nothing may change channel behind it except
  /// an explicit OK on a row (see [LiveZapController.handleCommand]).
  bool get _zapListOpen => _zap?.quickListOpen ?? false;

  /// A zap keypress deliberately does **not** call [_handlePlaybackInput]:
  /// revealing the chrome on the first Up would hand the second Up to the
  /// control row instead of the next channel, which is the opposite of what
  /// the key was pressed for. The banner is what acknowledges the press.
  bool _handleZapInput(ZapCommand command) => _handleZapCommand(command);

  /// `GUIDE` / `G` / the control row's quick-list button: open the list, or
  /// close it if it is already up. A dedicated opener that did nothing the
  /// second time reads as a dead key (and a dead button).
  void _toggleQuickList() {
    _handleZapInput(
      ZapCommand(
        _zapListOpen ? ZapCommandKind.closeList : ZapCommandKind.openList,
      ),
    );
  }

  /// Whether this route can open the quick list at all — what gates the
  /// control row's quick-list button on the shared Flutter overlay. Live plus
  /// a zap session; the pointer/touch counterpart of the `G`/`GUIDE` keys,
  /// which is the only way a mouse or a finger can reach the list.
  bool get _zapEnabled => _zap != null && _isLive;

  /// Whether the transport carries the previous/next entry pair.
  ///
  /// Live comes from a [zap] controller, VOD from a [vodStep] session; either
  /// one makes the pair mean something, and neither does on its own. **Both or
  /// neither**: the pair is drawn as a unit, and half a pair would be a button
  /// that can only ever be dead.
  ///
  /// Deliberately not derived from "is there a sibling" — the session is a
  /// launch-site artefact and answering "no siblings" as "no pair" would make
  /// the transport **reflow when the user reaches the end of a season**, which
  /// is exactly when the button is still the way back. The press is the thing
  /// that answers null.
  bool get _canStepEntry => _zapEnabled || _vodStep != null;

  void _stepPreviousEntry() {
    // `channelDown`, not `previousChannel`: the "previous channel" command is
    // the *toggle* over the last-watched one, which is a different question
    // from "the one before this in the list". Random zapping is applied inside
    // the controller, so this button obeys the same preference PgDn does.
    if (_vodStep != null && !_zapEnabled) {
      _stepVodEntry(previous: true);
      return;
    }
    if (!_zapEnabled) return;
    _handleZapInput(const ZapCommand(ZapCommandKind.channelDown));
  }

  void _stepNextEntry() {
    if (_vodStep != null && !_zapEnabled) {
      _stepVodEntry(previous: false);
      return;
    }
    if (!_zapEnabled) return;
    _handleZapInput(const ZapCommand(ZapCommandKind.channelUp));
  }

  /// The error panel's **Ignore**: remember that this title cannot play here,
  /// then move on to the next playable sibling.
  ///
  /// The title then counts as done: the card shows it finished, the unwatched
  /// lists skip it, and both the Next button and auto-advance step over it
  /// (see `next_video_policy.dart`). It is *not* marked watched — a failed open
  /// is usually this device's route, so the ignore is local and a successful
  /// playback clears it again.
  ///
  /// With nothing after it the player closes: leaving the same error on screen
  /// for a title that is already marked is a dead end, and the list is where
  /// the user can see it is now counted as done.
  Future<void> _ignoreCurrentTitle() async {
    final playback = widget.playback;
    if (playback == null || _isLive) {
      // Live has no "watched" notion and no sibling to step to.
      _back();
      return;
    }
    await playback.db.markMediaIgnored(
      playback.sourceId,
      playback.kind,
      playback.itemId,
    );
    _logPlayback('vod ignore id=${playback.itemId} (error panel)');
    final before = _vodIndex;
    await _stepVodEntry(previous: false);
    if (!mounted) return;
    // The cursor only moves after a stream came back, so an unchanged index
    // means there was nothing playable left (or the next one failed to resolve
    // too — the panel then stays, for that title, and can be ignored in turn).
    if (_vodIndex == before) _back();
  }

  /// Plays the VOD sibling one step away, if the session has one.
  ///
  /// Three deliberate differences from [_zapPlay]:
  ///
  /// - **No random, no wrap.** The neighbour comes from [vodStepIndex] (or
  ///   [firstVodStepIndex] forward), which answers null at both ends; a live
  ///   zap's whole justification is that a channel list has no ends. Reusing
  ///   `channelUp`/`channelDown` here would also drag the random-zapping
  ///   preference into a film, where "random" has no meaning.
  /// - **Resolve first, then commit.** The cursor moves only after a stream
  ///   came back, so a failed resolve leaves the user on the episode they can
  ///   still see instead of silently skipping one. A live zap can be as cavalier
  ///   as it likes there because it reverts the cursor on failure.
  /// - **Reuses the same reopen** `_zapPlay` uses for embedded and the Windows
  ///   native HWND. VOD opens native there, and that surface cannot adopt a
  ///   different engine anyway, so "step" and "zap" are the same operation once
  ///   the stream is in hand.
  ///
  /// **Stepping forward obeys the "Next video already watched" setting**, the
  /// same policy auto-advance uses: under `resumeOrSkip` a finished sibling is
  /// stepped over and a partly-watched one is resumed. Before this the button
  /// walked to the literal neighbour and played it from the top, so the setting
  /// silently did nothing on a manual Next — reported right after a failed
  /// title, when the Next button is the only way forward. Stepping **back** is
  /// deliberately literal: Previous means "the one before this", and skipping
  /// backwards would make the two buttons disagree about what "previous" is.
  Future<void> _stepVodEntry({required bool previous}) async {
    final session = _vodStep;
    final index = _vodIndex;
    final playback = widget.playback;
    if (session == null || index == null || _steppingVod) return;
    // Guards against a second step landing while the first is still resolving;
    // with the skip walk below this now covers several database reads as well.
    _steppingVod = true;
    try {
      // Read for **both** directions: forward needs them for the skip walk,
      // backward for the one question it does ask about them — whether the
      // title it lands on is already finished, in which case there is nothing
      // to resume into (see the resume rule below).
      final watched = playback != null
          ? await playback.db.readWatchedIds(
              playback.sourceId,
              playback.kind,
            )
          : const <String>{};
      // An ignored title never played, but it is done as far as moving on goes
      // — otherwise a broken episode is offered again on every press.
      final ignored = playback != null
          ? await playback.db.readIgnoredIds(
              playback.sourceId,
              playback.kind,
            )
          : const <String>{};
      Future<NextVideoAction> decide(int candidate) async {
        if (previous || playback == null) {
          return NextVideoAction.playFromStart;
        }
        final item = session.items[candidate];
        final resume = await playback.db.readPlaybackPosition(
          playback.sourceId,
          playback.kind,
          item.id,
        );
        return nextVideoActionFor(
          behavior: playback.nextBehavior,
          fullyWatched:
              watched.contains(item.id) || ignored.contains(item.id),
          hasResume: resume != null,
        );
      }

      final target = previous
          ? vodStepIndex(
              length: session.items.length,
              index: index,
              previous: true,
            )
          : await firstVodStepIndex(
              length: session.items.length,
              from: index + 1,
              actionFor: decide,
            );
      if (target == null) {
        // The end of the list is an answer, not an error: no beep, the picture
        // keeps playing. Same as pressing an already-selected card. Logged when
        // it was the *skip* rule that exhausted the list, which is otherwise
        // indistinguishable from "no more episodes" in a diagnostics export.
        if (!previous && index + 1 < session.items.length) {
          _logPlayback(
            'vod step next: every remaining title is already watched '
            '(policy=${widget.playback?.nextBehavior.storageValue})',
          );
        }
        return;
      }
      final item = session.items[target];
      final action = await decide(target);
      // The saved position is honoured in **both** directions, for different
      // reasons — the rule itself lives in [vodStepResumePosition], which pins
      // "a forward step obeys the policy, a backward one restores the title's
      // own position, a finished title is never resumed".
      final saved = playback == null
          ? null
          : await playback.db.readPlaybackPosition(
              playback.sourceId,
              playback.kind,
              item.id,
            );
      final resume = vodStepResumePosition(
        previous: previous,
        action: action,
        fullyWatched: watched.contains(item.id) || ignored.contains(item.id),
        saved: saved?.position,
      );
      _logPlayback(
        'vod step ${previous ? 'previous' : 'next'} target=${item.id}'
        ' (${action.name})',
      );
      StreamInfo? stream;
      try {
        stream = await session.resolve(item);
      } catch (error) {
        _logPlayback(
          'warn vod step resolve failed id=${item.id} '
          'detail=${_redactPlayback(error.toString())}',
        );
      }
      if (!mounted) return;
      if (stream == null) {
        // Cursor deliberately left where it was - see the doc comment.
        return;
      }
      // Remember where the *outgoing* title was before the stream is swapped:
      // the native Activity only reports its position on exit, so without this
      // the item being left behind kept whatever it had from an earlier session
      // (or nothing at all) — reported as "the position is not remembered when I
      // press Next".
      await _persistPlaybackPosition();
      // The outgoing title is done for this session — ask the cloud for the send
      // now rather than letting its 30-second ticket outlive the step.
      widget.playback?.db.requestWatchSync();
      if (!mounted) return;
      _vodIndex = target;
      _vodTitle = item.title;
      _steppingVod = false;
      await _reopenOnCurrentSurface(
        stream,
        item.title,
        resume: resume,
        duration: saved?.duration,
      );
    } finally {
      _steppingVod = false;
    }
  }

  /// Guards against a second step landing while the first is still resolving:
  /// two overlapping `resolveMedia` calls would race on the single provider
  /// connection and leave the cursor describing a stream that lost.
  bool _steppingVod = false;

  /// Guards the auto-advance path against a re-entrant completion — a resolve or
  /// reopen that (however briefly) re-emits `completed` must not cascade into a
  /// second advance from a cursor that already moved.
  bool _advancingVod = false;

  /// Swaps the playing stream on whatever surface this route already holds.
  ///
  /// Shared with [_zapPlay] because a VOD step and a live zap end in the same
  /// place — a different URL on the current surface — and the parts that differ
  /// (title, live-only watchdog flags) are set by the caller before this runs.
  ///
  /// [entry] is the live channel behind this swap, and it is **not optional for
  /// live**: Android's Activity and iOS's presented controller own the engine
  /// and receive a `zapTo` carrying the channel, so dropping it would silently
  /// turn every live zap on those platforms into a log line. A VOD step has no
  /// such vocabulary yet, and passes none — which is why it can be absent.
  ///
  /// [resume] seeks the newly opened stream to a saved position once its
  /// duration is known — the auto-advance "continue" behaviour, and the
  /// per-title resume a manual next/previous step carries. It reaches the
  /// surfaces that share this `_player` (embedded and the Windows native HWND)
  /// through [_pendingEmbeddedResume], exactly like the launch resume, and
  /// Android's Activity through the `resumeMs` field of `zapTo`; a live zap
  /// passes none.
  ///
  /// [duration] is that saved position's own length, carried for the **chrome**:
  /// the native scrubber draws it as the total until the new stream reports one
  /// of its own, instead of showing a resumed position against `0:00`.
  Future<void> _reopenOnCurrentSurface(
    StreamInfo stream,
    String title, {
    ZapEntry? entry,
    Duration? resume,
    Duration? duration,
  }) async {
    if (!mounted) return;
    _stream = stream;
    // A new stream deserves its own single escalation chance and its own HDR
    // probe — the flags are otherwise spent for the whole session.
    _windowsEscalated = false;
    _linuxEscalated = false;
    _hdr10Plus = false;
    _lastVideoParamsLog = null;
    // The stop below was ours, not a drop: reset every watchdog counter so the
    // new stream starts on a clean stall clock and full backoff budget.
    _reconnectAttempt = 0;
    _lastReconnectMs = 0;
    _stalledSinceMs = 0;
    _buffering = false;
    _endedPending = false;
    if (_separateEngineOwnsPlayback && !_usesLinuxNativeSurface) {
      // Android's Activity / iOS's presented controller own the engine; they
      // stop, rebuild if the headers or preset changed, and reload.
      if (entry != null) {
        await _invokeNativeZapTo(stream, entry);
      } else if (Platform.isAndroid) {
        // A film/episode step: no channel fields, but `applyZap` is generic
        // enough and the Activity keeps playing the new locator in place. The
        // saved position rides along - the Activity cannot read the store - and
        // so does the length that row carries, for the scrubber.
        await _invokeNativeReload(
          stream,
          title,
          resume: resume,
          duration: duration,
        );
      } else {
        // iOS's presented controller has no generic reload; reopening the Dart
        // engine behind it would put two engines on one stream.
        _logPlayback('warn vod step on a separate native engine is not wired');
        return;
      }
    } else if (_linuxNativeSession != null) {
      final session = _linuxNativeSession!;
      await _applyLinuxLiveStreamLavfOption(session, stream.url);
      await session.command(
        LinuxNativeSession.buildHeaderFieldsCommand(stream.headers),
      );
      await session.command(['set_property', 'force-media-title', title]);
      // A separate mpv process, so [_pendingEmbeddedResume] cannot reach it and
      // a resumed sibling plays from the top here. That is the same limitation
      // the manual previous/next pair has on this surface; HDR-on-Wayland VOD is
      // the only way to reach it at all.
      await session.command(['loadfile', stream.url, 'replace']);
      await _pushLinuxOverlayState();
    } else {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        await _applyLiveStreamLavfOption(stream.url);
        for (final option in mpvBufferOptions(_bufferPreset).entries) {
          try {
            await platform.setProperty(option.key, option.value);
          } catch (error) {
            _logPlayback('warn mpv step ${option.key} failed: $error');
          }
        }
        if (stream.headers.isNotEmpty) {
          await _setNativeHeaderOptions(platform, stream.headers);
        }
      }
      // Armed before the open, so the duration listener seeks the *new* stream
      // once its length is known (a cold seek right after open can beat the
      // demuxer). Cleared unconditionally: a step without a resume must not
      // inherit the previous title's pending seek.
      _pendingEmbeddedResume = (resume != null && resume > Duration.zero)
          ? resume
          : null;
      // A VOD step/auto-advance is the same viewing session moving to the next
      // file: the viewer's chosen speed (1.25x, 1.5x, …) must survive the
      // reopen. A live zap starts at normal speed by design.
      final keepRate = stream.isLive ? 1.0 : _player.state.rate;
      await _player.open(
        Media(
          stream.url,
          httpHeaders: stream.headers.isEmpty ? null : stream.headers,
        ),
      );
      if (!stream.isLive && keepRate != 1.0) {
        await _player.setRate(keepRate);
      }
    }
    if (!mounted) return;
    setState(() {});
    await _syncNativeControlState();
    _ensureVodDescription();
  }

  /// A `zap:` command string from the overlay's quick-list pointer gestures —
  /// a row click, or a wheel notch.
  ///
  /// Parsed rather than cast, and through the **same** [_handleZapCommand] the
  /// keys and the Windows GDI overlay's `nativeControl` post reach, so a mouse
  /// press cannot become a second way into the controller. An unparseable
  /// string is dropped exactly as the native path drops it; the overlay only
  /// ever emits `zap:move:<delta>` and `zap:activate`.
  void _handleQuickListPointerCommand(String raw) {
    final command = parseZapCommand(raw);
    if (command == null) return;
    _handleZapCommand(command);
  }

  Future<void> _open() async {
    if (mounted) setState(() => _error = null);
    _showNativeControls(scheduleHide: false);
    _ensureVodDescription();
    _logPlayback(
      'open live=$_isLive url=${_redactPlayback(_stream.url)} '
      'surface=${_usesWindowsNativeSurface
          ? 'native-windows'
          : _usesLinuxNativeSurface
          ? (widget.preferLinuxNative ? 'linux-native-attempt' : 'linux-embedded')
          : 'embedded'} '
      'headers=${_stream.headers.keys.join(',')} '
      'volume=${playbackAudioSession.applied.toStringAsFixed(0)} '
      'muted=${playbackAudioSession.muted} '
      'instance=${identityHashCode(this)} adopted=${widget.existingPlayer != null}',
    );

    if (await _tryOpenNativeHdrPlayer()) {
      if (mounted) setState(() => _nativePlaybackLaunched = true);
      // iOS: seed the presented controller's chrome and its `MPNowPlayingInfo`
      // entry with the presentation state (title, source, EPG, favorite). The
      // `open` payload carried the same fields, but this is the only push the
      // route makes deterministically once the controller exists, and it is
      // what keeps Now Playing correct after a live EPG rollover. Inert
      // everywhere else — `_drivesNativeControlState` is false on Android, and
      // Windows never reaches this branch.
      unawaited(_syncNativeControlState());
      // The native Activity now owns playback of this stream from scratch —
      // an adopted (preview) player isn't rendered anywhere and would just
      // waste decode/bandwidth (and, if unmuted, double up audio) left
      // running behind it.
      if (widget.existingPlayer != null) unawaited(_player.pause());
      _hasOpened = true;
      return;
    }

    if (_usesLinuxNativeSurface && widget.preferLinuxNative) {
      // Wayland+HDR same-channel handoff ([FullscreenHandoff.stopResolveFresh]):
      // the channel list already stopped the preview and re-resolved [stream]
      // fresh (the native mpv process can't adopt a running engine, so no
      // existingPlayer was handed over). Go straight to native — this is the
      // honest fresh-open cost of real Wayland HDR output. SDR and X11 never
      // set this flag (native buys nothing there); they open embedded below,
      // and only escalate to native if the source turns out to be PQ/HLG on
      // Wayland (see `_maybeEscalateLinuxNative`).
      if (await _startLinuxNativeSession(_stream)) return;
      _logPlayback('native linux player unavailable; using embedded fallback');
    }

    // Adopted-handoff path that failed to launch natively: the preview's shared
    // engine was deliberately left playing (seamless handoff), but this route is
    // now about to open the stream itself — silence the engine or the audio
    // doubles up behind the embedded fallback.
    if (widget.adoptNativePreview) {
      try {
        await const MethodChannel(
          'iptvs/native_preview',
        ).invokeMethod<void>('pause');
      } catch (_) {}
    }

    int? nativeWindowHandle;
    if (_usesWindowsNativeSurface) {
      nativeWindowHandle = await _createWindowsNativeHdrSurface();
      if (nativeWindowHandle == null) {
        // No native HWND to hand mpv's `wid`/`vo` to: proceeding would leave
        // audio-only playback behind a black overlay with no visible failure
        // (embeddedVideoOptionsForPlatform() is empty on Windows and
        // _controller is null, so nothing ever renders). Surface the same
        // error/Retry overlay VOD errors use instead — Retry re-runs _open,
        // including this surface-creation attempt.
        if (mounted) {
          setState(() {
            _nativePlaybackLaunched = false;
            _error = "Couldn't create the video surface.";
          });
        }
        return;
      }
    } else if (mounted) {
      // The embedded surface is taking over (on Android: the native channel
      // itself failed). Build the VideoController now, before the mpv options
      // below land — its creation sets `vo`/`hwdec` itself, and on Android it
      // was deliberately skipped until this point.
      _ensureEmbeddedController();
      setState(() {
        _nativePlaybackLaunched = false;
        _nativeLaunchFailed = true;
      });
      // iOS: media_kit no longer activates `AVAudioSession` itself
      // (`iosManageAudioSession: false`), so this engine would play **silently**
      // until the route claims the session. Awaited so the claim lands before
      // mpv brings its audio output up. Reached both by an mpv-routed open
      // (`selectIosEngine` chose mpv, so `_tryOpenNativeHdrPlayer` declined) and
      // by an AVPlayer-routed open whose native launch failed outright. Inert on
      // every other platform.
      await _iosAudioSession.acquire();
    }

    // Keep a backward cache so scrubbing back through a VOD doesn't refetch
    // already-downloaded data. (Forward cache comes from bufferSize above.)
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await _configureNativePlayer(platform, nativeWindowHandle);
    }

    // headers carry things like a MAG User-Agent for Stalker; empty for plain HLS.
    if (_stream.headers.isNotEmpty && platform is NativePlayer) {
      await _setNativeHeaderOptions(platform, _stream.headers);
    }

    // An adopted player is already open and playing this exact stream — the
    // preview it came from resolved and opened it moments ago. On Windows that
    // only holds once the native HDR surface above was actually created (the
    // properties just applied re-pointed its video output at that surface); if
    // surface creation failed, fall through to a fresh open like any other
    // Windows playback. Off Windows there's no separate surface to switch —
    // the embedded VideoController already adopted the same player/controller.
    final adopting = widget.existingPlayer != null;
    final canSkipOpen =
        adopting &&
        !_hasOpened &&
        (!_usesWindowsNativeSurface || nativeWindowHandle != null);
    if (canSkipOpen && _usesWindowsNativeSurface) _didWindowsHotSwap = true;
    if (!canSkipOpen) {
      await _player.open(
        Media(
          _stream.url,
          httpHeaders: _stream.headers.isEmpty ? null : _stream.headers,
        ),
      );
    }
    // The live preview is muted **by design** (unprompted sound on a television
    // is a worse failure than a silent picture), so an adopted engine arrives at
    // zero volume and has to be given the *user's* level back — not a hard 100,
    // which is what this used to write and which silently un-muted anyone who
    // had muted or turned the sound down. Reading the session is what makes the
    // preview's deliberate silence a property of the preview rather than a mute
    // the user never asked for.
    //
    // Applied on a **fresh** open too, which is the other half: a zap builds a
    // new engine at media_kit's default 100, so without this a user who muted
    // un-muted themselves by changing channel.
    await playbackAudioSession.apply(_player);
    if (canSkipOpen) await _player.play();
    _showNativeControls();
    _hasOpened = true;
  }

  Future<bool> _tryOpenNativeHdrPlayer() async {
    // Android always tries (engine selection happens inside HdrPlayerActivity).
    // iOS only tries when `selectIosEngine` picked AVPlayer — an mpv-routed
    // stream must never present the native controller, since the presented
    // controller has no libmpv of its own (libmpv is only reachable from Dart
    // via media_kit; see docs/ios.md "engineFailed is a cross-language
    // handoff").
    if (!Platform.isAndroid && !(Platform.isIOS && _usesIosAvPlayer)) {
      return false;
    }
    final platformName = Platform.isIOS ? 'ios' : 'android';
    // Settings → Proxy: this kind's stream, opened through the configured
    // proxy when the user asked for it. Resolved before the payload because the
    // Activity reads it once at launch.
    final streamProxy = await _resolveStreamProxy();
    try {
      final opened = await _nativeHdrPlayer
          .invokeMethod<bool>('open', {
            'url': _stream.url,
            'title': _title,
            if (_sourceName != null) 'sourceName': _sourceName,
            'headers': _stream.headers,
            'isLive': _stream.isLive,
            'bufferPreset': _bufferPreset.storageName,
            // The stream's own route, for the native engines that fetch it
            // themselves (ExoPlayer's data source, mpv's `http-proxy`). A
            // direct connection sends nothing — the shape every build before
            // this setting had.
            if (Platform.isAndroid && streamProxy != null) ...{
              'proxyHost': streamProxy.host,
              'proxyPort': streamProxy.port,
              // 'HTTP' or 'SOCKS'; the Activity accepts both, mpv's option
              // spells the scheme out.
              'proxyType': streamProxy.type,
            },
            // So the native fullscreen player opens on the same mode the rest
            // of the app is in, rather than its own compiled-in default.
            'aspect': kAspectModes[_aspectModeIndex].label,
            'aspectPinned': _aspectPinned,
            'globalAspect': playerAspectLabel.value ?? '',
            // Android-only: iOS has no shared-engine adoption to ask for (see
            // docs/ios.md "Known parity gaps" — every AVPlayer open is a fresh
            // resolve, and an `IosSharedEngine` analogue is a deferred idea).
            if (Platform.isAndroid) 'adoptShared': widget.adoptNativePreview,
            // Whether the native overlay should draw the previous/next pair:
            // live zapping and VOD stepping both, decided by the route.
            'stepEnabled': _canStepEntry,
            // Android starts a fresh audio session per Activity; hand it the
            // persisted level/mute or every channel change would come back
            // loud. 0..1, matching the native player's own volume scale.
            if (Platform.isAndroid) ...{
              'volume': (playbackAudioSession.applied / 100).clamp(0.0, 1.0),
              'muted': playbackAudioSession.muted,
              // Audible level kept separately so unmuting restores it instead
              // of 100% after a muted session.
              'audibleVolume': (playbackAudioSession.volume / 100).clamp(
                0.1,
                1.0,
              ),
            },
            'resumeMs': widget.playback?.resumeFrom?.inMilliseconds ?? 0,
            // The length the store already knows for that title, so the native
            // scrubber has a total while the stream is still being prepared.
            'durationMs': widget.playback?.resumeDuration?.inMilliseconds ?? 0,
            'canFavorite': _canFavorite,
            'isFavorite': _favorite,
            // Whether this route has a zap session at all — what gates the
            // native overlay's quick-list button, the pointer half of
            // `GUIDE`/`G` (see docs/player.md, "The opener in the control
            // row"). Read off `widget.zap`, not `_zapEnabled`, because the
            // `open` payload is built before `_isLive` can change and the
            // natives read it as `EXTRA_ZAP_ENABLED` once, at launch; they
            // fail closed, so an older build that doesn't send it simply
            // draws no button.
            'zapEnabled': widget.zap != null,
            // Device-wide chrome preferences, for the natives that have no
            // other way to learn them: Android seeds its Compose overlay from
            // these Intent extras once at launch (its Activity has no inbound
            // control-state channel), and iOS decodes them into its
            // PlayerChromeState. Both **fail closed to on**, i.e. to exactly
            // what every surface draws today, so a native that never receives
            // them renders the unchanged chrome rather than losing a badge.
            //
            // Sent even though the values cannot change while this route is
            // open (Settings is unreachable from the player) — this is read
            // once, and a route launched later after a toggle must still see
            // the current value.
            'showClock': showPlayerClock.value,
            'showPlaybackTimes': showPlaybackTimes.value,
            'showChannelName': showChannelName.value,
            'seekStepSeconds': seekStepSeconds.value,
            // Which optional controls to draw, as the comma list of wire names
            // `PlayerControl.storageName` defines. Read once at launch, like the
            // two chrome preferences above: Settings is unreachable while a
            // player route is open, so a live listener would never fire.
            'hiddenControls': playerControlsPrefs.value.wireValue,
            // What a double tap on the picture does (Settings → "Double tap on
            // the picture"). Same fail-open shape: absent reads as the default.
            'doubleTap': doubleTapAction.value.storageValue,
            // Which side of the picture changes the volume on a vertical swipe;
            // the other side changes the brightness (Android). Read once at
            // launch, from the notifier the Settings tile writes.
            'volumeSwipeOnLeft': volumeSwipeOnLeft.value,
            if (kDebugMode && PlayerScreen.debugSoakAutoCloseMs != null)
              'soakAutoCloseMs': PlayerScreen.debugSoakAutoCloseMs,
            ..._epgPayload(),
            'subtitles': _stream.subtitles
                .map(
                  (subtitle) => {
                    'url': subtitle.url,
                    'label': subtitle.label,
                    if (subtitle.language != null)
                      'language': subtitle.language,
                  },
                )
                .toList(growable: false),
          })
          .timeout(_nativeOpenTimeout);
      _logPlayback(
        opened == true
            ? 'native hdr player launched platform=$platformName'
            : 'native hdr player unavailable platform=$platformName',
      );
      if (opened == true) {
        // The native overlay now exists; seed its overflow-menu checkmarks.
        unawaited(_pushZapModes());
      }
      return opened == true;
    } on TimeoutException {
      _logPlayback('native hdr player timed out platform=$platformName');
      return false;
    } on MissingPluginException catch (error) {
      _logPlayback('native hdr player missing: $error');
      return false;
    } on PlatformException catch (error) {
      _logPlayback('native hdr player failed: ${error.code} ${error.message}');
      return false;
    }
  }

  Future<int?> _createWindowsNativeHdrSurface() async {
    if (!Platform.isWindows) return null;
    try {
      final handle = await _nativeHdrPlayer
          .invokeMethod<int>('createSurface', {'topInset': 0, 'bottomInset': 0})
          .timeout(_nativeOpenTimeout);
      if (handle == null || handle == 0) {
        _logPlayback('native hdr surface unavailable platform=windows');
        return null;
      }
      _windowsNativeSurface = handle;
      if (mounted) setState(() => _nativePlaybackLaunched = true);
      await _syncNativeControlState();
      // **The GDI overlay's live toggles and pace ladder come from this push.**
      // The Android/Linux open path seeds them right after its own open, but the
      // Windows surface is created here instead — so the hold on the auto-switch
      // button found an empty ladder and did nothing (reported as "choosing the
      // zapping pace by a long press does not work on Windows").
      unawaited(_pushZapModes());
      _logPlayback('native hdr surface created platform=windows hwnd=$handle');
      // Seed the native GDI overlay with the cursor's identity/EPG/mode state
      // right away, so its bottom bar (identity row, programme strip and the
      // random/auto-switch status chip) matches the embedded Flutter overlay
      // from the first frame instead of only after the first zap.
      unawaited(_pushZapBanner());
      return handle;
    } on TimeoutException {
      _logPlayback('native hdr surface timed out platform=windows');
      return null;
    } on MissingPluginException catch (error) {
      _logPlayback('native hdr surface missing: $error');
      return null;
    } on PlatformException catch (error) {
      _logPlayback('native hdr surface failed: ${error.code} ${error.message}');
      return null;
    }
  }

  void _scheduleWindowsNativeTeardown({bool prepared = false}) {
    if (!Platform.isWindows || _nativeTeardownScheduled) return;
    _nativeTeardownScheduled = true;
    if (!prepared) unawaited(_prepareWindowsNativeExit());
  }

  Future<void> _prepareWindowsNativeExit() async {
    if (!Platform.isWindows) return;
    unawaited(_player.setVolume(0));
    unawaited(_player.pause());
    try {
      await _nativeHdrPlayer
          .invokeMethod<bool>('prepareExit')
          .timeout(_nativeExitTimeout);
    } on TimeoutException {
      _logPlayback('native hdr prepare exit timed out platform=windows');
    } catch (error) {
      _logPlayback('native hdr prepare exit failed: $error');
    }
    // Tear down our own tracking regardless of the native reply — we're
    // leaving the native surface, so a hung/failed prepareExit must not strand
    // the Dart state (and block the route pop) with a stale surface handle.
    _windowsNativeSurface = null;
    _isNativeFullscreen = false;
    _embeddedWindowFullscreen = false;
    _miniReturnFullscreen = false;
    _nativeControlsVisible = true;
  }

  Future<void> _setNativeFullscreen(bool fullscreen) async {
    if (!Platform.isWindows) return;
    try {
      final changed = await _nativeHdrPlayer.invokeMethod<bool>(
        'setFullscreen',
        {'fullscreen': fullscreen, 'pinControls': !_player.state.playing},
      );
      if (mounted) {
        setState(() {
          _isNativeFullscreen = changed ?? fullscreen;
          // The native surface owns the window now; the embedded flag must not
          // keep claiming fullscreen (see [_windowFullscreen]).
          _embeddedWindowFullscreen = false;
        });
      }
      await _syncNativeControlState();
      _showNativeControls(scheduleHide: _player.state.playing);
    } catch (error) {
      _logPlayback('native fullscreen failed: $error');
    }
  }

  Future<void> _toggleNativeFullscreen() async {
    if (!_usesWindowsNativeSurface) return;
    _showNativeControls(scheduleHide: _player.state.playing);
    await _setNativeFullscreen(!_isNativeFullscreen);
  }

  /// Fullscreen for whichever surface is actually on screen.
  ///
  /// On **Windows this is a window operation, not a player one** — the runner's
  /// `setFullscreen` channel resizes the OS window, and `_setNativeFullscreen`
  /// gates only on `Platform.isWindows`, so it works just as well behind the
  /// embedded surface as behind the native one. The SDR path was previously
  /// sent to `media_kit_video`'s `toggleFullscreen`, which drives its own
  /// window handling and does nothing under this app's custom runner: the
  /// on-screen button (and `F`) were dead on the whole Windows SDR
  /// preview→fullscreen path while advertising themselves as working.
  ///
  /// On **Linux** `media_kit_video`'s toggle is not merely inert, it is wrong:
  /// `enterFullscreen` *pushes another route* holding a bare `Video` with
  /// media_kit's own stock controls. `PlayerScreen` is already a fullscreen
  /// route, so that would swap this app's entire overlay — EPG, badges,
  /// favourite star, go-to-live, the track menus, the Back ladder — for
  /// media_kit's default chrome, on top of the player the user is already in.
  /// Only the *window* half of what it does is wanted, which is exactly what
  /// `defaultEnterNativeFullscreen`/`defaultExitNativeFullscreen` are.
  ///
  /// Tracked in [_embeddedWindowFullscreen] because those two helpers are
  /// one-way calls with no state of their own.
  /// Whether the window is fullscreen on **either** Windows path.
  ///
  /// Two flags exist because the two surfaces enter fullscreen by different
  /// means: the native HWND through the runner's `setFullscreen` (which replies
  /// authoritatively), the embedded surface through `EnterNativeFullscreen`
  /// (a pure window call that never touches the native state). The overlay's
  /// fullscreen button draws "leave" from this, so reading only one of them left
  /// the "enter" glyph up while the window was already fullscreen.
  bool get _windowFullscreen =>
      _isNativeFullscreen || _embeddedWindowFullscreen;

  Future<void> _toggleFullscreenForCurrentSurface() async {
    // The native surface owns the GDI control overlay, so it alone may go
    // through `_toggleNativeFullscreen`.
    if (_usesWindowsNativeSurface) {
      await _toggleNativeFullscreen();
      return;
    }
    if (Platform.isWindows || Platform.isLinux) {
      // **Not `_setNativeFullscreen`.** That is not a pure window call: it
      // ends with `_syncNativeControlState()` + `_showNativeControls()`, which
      // on the *embedded* path spawns the native GDI control overlay — a
      // layered Win32 window whose teardown only the native surface manages.
      // It then outlived the player route and sat over the channel list
      // eating input. `Utils.EnterNativeFullscreen` is the window half on its
      // own, with no controls and no route push.
      //
      // The *direction* comes from [_windowFullscreen], never from
      // [_embeddedWindowFullscreen]: PiP restores fullscreen through the
      // **native** path, so the embedded flag still reads false while the window
      // is already fullscreen — asking to "enter" again did nothing and the
      // button kept drawing the "leave" glyph ("exiting fullscreen leaves the
      // second icon on screen").
      await _setEmbeddedWindowFullscreen(!_windowFullscreen);
      return;
    }
    _embeddedSurfaceKey.currentState?.togglePlayerFullscreen();
  }

  Future<void> _setEmbeddedWindowFullscreen(bool fullscreen) async {
    if (_windowFullscreen == fullscreen) return;
    try {
      await (fullscreen
          ? defaultEnterNativeFullscreen()
          : defaultExitNativeFullscreen());
      // The window is now this surface's to describe: the native flag cannot
      // stay set, or [_windowFullscreen] would keep claiming fullscreen.
      _embeddedWindowFullscreen = fullscreen;
      _isNativeFullscreen = false;
      if (mounted) setState(() {});
    } catch (error) {
      _logPlayback('window fullscreen failed: $error');
    }
  }

  /// Whether [_toggleFullscreenForCurrentSurface] has put the *window* into
  /// fullscreen on the Linux embedded path.
  bool _embeddedWindowFullscreen = false;

  // Windows always-on-top mini-player: a compact frameless topmost window,
  // draggable by its video area. Toggled with P (and M on the native surface);
  // the native side owns the geometry and restores the previous placement on
  // exit. The native HWND surface draws a GDI mini bar; the embedded surface
  // draws the compact bar in Flutter instead (see PlayerVideoSurface).
  bool _isNativeMiniPlayer = false;

  /// Whether the mini-player was entered from fullscreen — i.e. whether its
  /// restore button returns to fullscreen rather than to a normal window.
  bool _miniReturnFullscreen = false;

  /// The PiP frame the user left last time, or null on first use. Stored by the
  /// runner's `miniPlacementChanged` in the same keychain the window placement
  /// uses; `x,y,width,height` in physical frame pixels.
  Future<Map<String, int>?> _savedMiniPlacement() async {
    try {
      final raw = await const AppSettingsStore().miniPlayerPlacement();
      if (raw == null) return null;
      final parts = raw.split(',');
      if (parts.length != 4) return null;
      final values = parts.map(int.tryParse).toList();
      if (values.any((v) => v == null)) return null;
      final width = values[2]!;
      final height = values[3]!;
      if (width < 160 || height < 90) return null;
      return {
        'x': values[0]!,
        'y': values[1]!,
        'width': width,
        'height': height,
      };
    } catch (_) {
      return null;
    }
  }

  Future<void> _recordMiniPlacement(Object? args) async {
    if (args is! Map) return;
    final x = args['x'];
    final y = args['y'];
    final width = args['width'];
    final height = args['height'];
    if (x is! int || y is! int || width is! int || height is! int) return;
    if (width < 160 || height < 90) return;
    try {
      await const AppSettingsStore().setMiniPlayerPlacement(
        '$x,$y,$width,$height',
      );
    } catch (error) {
      _logPlayback('mini placement store failed: $error');
    }
  }

  Future<void> _toggleNativeMiniPlayer() async {
    // Windows only, but both surfaces: the window restyle is the runner's, and
    // the embedded surface draws its own compact bar in Flutter while the
    // native HWND surface gets the GDI one.
    if (!Platform.isWindows) return;
    try {
      final entering = !_isNativeMiniPlayer;
      final placement = entering ? await _savedMiniPlacement() : null;
      // The compact window takes the picture's shape; the runner falls back to
      // 16:9 when this is null.
      final pictureAspect = entering ? await _videoDisplayAspect() : null;
      if (entering) {
        // Remember where this PiP returns to, so its restore button can draw
        // the destination rather than a generic (and misleading) arrow.
        _miniReturnFullscreen = _windowFullscreen;
      }
      final mini = await _nativeHdrPlayer.invokeMethod<bool>('setMiniPlayer', {
        'mini': entering,
        ...?placement,
        'aspect': ?pictureAspect,
      });      if (!mounted) return;
      setState(() => _isNativeMiniPlayer = mini ?? !_isNativeMiniPlayer);
      _logPlayback('native mini-player=$_isNativeMiniPlayer');
      await _syncNativeControlState();
    } catch (error) {
      _logPlayback('native mini-player failed: $error');
    }
  }

  /// The picture's **display** aspect, straight from mpv.
  ///
  /// `video-params/aspect` already accounts for non-square pixels; the stream's
  /// coded `width/height` does not (720x576 anamorphic is 1.25 there and 1.78 on
  /// screen), which is why deriving the PiP window from the coded frame left
  /// letterbox bars above and below a 16:9 channel. Null when the player is not
  /// an mpv surface or the property is not up yet — the runner then uses 16:9.
  Future<double?> _videoDisplayAspect() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return null;
    try {
      final raw = await platform.getProperty('video-params/aspect');
      final value = double.tryParse(raw.trim());
      if (value != null && value >= 1.0 && value <= 3.0) return value;
    } catch (error) {
      _logPlayback('display aspect unavailable: ${_redactPlayback('$error')}');
    }
    return null;
  }

  /// The embedded PiP bar's Close: native close path, so the close-to-tray
  /// preference still owns whether this hides or quits.
  Future<void> _closeWindow() async {
    if (!Platform.isWindows) return;
    try {
      await _nativeHdrPlayer.invokeMethod<void>('closeWindow');
    } catch (error) {
      _logPlayback('close window failed: ${_redactPlayback('$error')}');
    }
  }

  Future<dynamic> _handleNativeHdrMethodCall(MethodCall call) async {
    if (!mounted) return null;
    if (call.method == 'nativeInput') {
      final ignoreUntil = _ignoreNativeInputUntil;
      if (ignoreUntil != null && DateTime.now().isBefore(ignoreUntil)) {
        return;
      }
      _showNativeControls();
    } else if (call.method == 'nativeControl') {
      final command = call.arguments?.toString();
      if (command != null) await _handleNativeControlCommand(command);
    } else if (call.method == 'miniPlayerChanged') {
      // Authoritative mini-player state: entering fullscreen (F) leaves the
      // mini window natively, without going through the toggle below.
      final mini = call.arguments == true;
      if (mini != _isNativeMiniPlayer) {
        setState(() => _isNativeMiniPlayer = mini);
      }
    } else if (call.method == 'fullscreenChanged') {
      // Same authority for fullscreen: entering PiP leaves fullscreen natively,
      // and without this Dart kept believing it was still fullscreen — the GDI
      // bar then drew "leave fullscreen" on a windowed player and the next
      // press asked for a direction that was already taken.
      final full = call.arguments == true;
      if (full != _isNativeFullscreen) {
        setState(() {
          _isNativeFullscreen = full;
          _embeddedWindowFullscreen = false;
        });
      }
    } else if (call.method == 'miniPlacementChanged') {
      // PiP frame after entry / each drag / each resize: persisted so the next
      // visit reopens exactly there, including after an app quit from PiP.
      await _recordMiniPlacement(call.arguments);
    } else if (call.method == 'nativeZap') {
      // The inbound half of the zap wire contract. The native surface names a
      // *command*, never a channel - it holds no list and no cursor (see
      // `live_zap_controller.dart`), so an unknown or malformed string is
      // simply dropped rather than guessed at.
      final args = call.arguments;
      final raw = args is Map ? args['command']?.toString() : null;
      final command = parseZapCommand(raw);
      if (command == null) {
        _logPlayback('native zap $raw: unknown command');
        return;
      }
      if (!_handleZapCommand(command)) {
        // The diagnostic for "the buttons stopped working": the command got
        // here, so the break is above the wire, and this names which of the
        // two conditions declined it. Never logged for a handled command —
        // zapping is hot, and a line per press would bury the export.
        _logPlayback(
          'native zap $raw declined (zap=${_zap != null} live=$_isLive '
          'vod=${_vodStep != null})',
        );
      }
    } else if (call.method == 'nativeResync') {
      // The overlay asks for its state again after a background cycle: the copy
      // of random zapping / auto-switch / pace it holds was seeded from the
      // open Intent and updated only by pushes, so it can be stale (reported as
      // "the switch in the player menu is wrong after returning"). Idempotent
      // and cheap — the same pushes a mode change sends.
      unawaited(_pushZapModes());
      if (_isLive) unawaited(_pushZapBanner());
    } else if (call.method == 'nativeGuide') {
      // A hold on OK with the chrome down in the native player: leave playback
      // and open the guide on this channel (see [_requestGuide]).
      debugPrint(
        'iptvs-guide nativeGuide live=$_isLive native=$_nativePlaybackLaunched',
      );
      unawaited(_requestGuide());
    } else if (call.method == 'nativeVolume') {
      // A mute/level chosen in the native player, reported **live** rather than
      // only through `nativeClosed`: a backgrounded Activity can be killed, and
      // the session it never told came back unmuted on the next open.
      final args = call.arguments;
      final level = args is Map ? args['volume'] : null;
      final muted = args is Map ? args['muted'] : null;
      if (level is num && muted is bool) {
        playbackAudioSession.recordReported(
          level: level.toDouble() * 100,
          muted: muted,
        );
        _logPlayback(
          'audio report live level=${(level.toDouble() * 100).toStringAsFixed(0)} '
          'muted=$muted',
        );
      }
    } else if (call.method == 'nativeAspect') {
      // Android's overlay cycles the aspect itself and used to report it only
      // in RESULT_ASPECT on exit. Every zap payload carries the label from
      // `_aspectModeIndex`, so a choice made in the player was reverted by the
      // next channel change. Adopt the native label here and persist it, so
      // both halves agree for the rest of the session.
      final args = call.arguments;
      final label = args is Map ? args['label']?.toString() : null;
      final index = aspectModeIndexOf(label);
      if (index >= 0 && index != _aspectModeIndex) {
        _aspectModeIndex = index;
        _persistAspectLabel(kAspectModes[index].label);
      }
    } else if (call.method == 'nativeAspectPin') {
      // The aspect menu in Android's overlay: pin the chosen mode to this
      // item. The Activity already applied it; adopt the label and store the
      // pin so the next open of this channel starts in it.
      final args = call.arguments;
      final label = args is Map ? args['label']?.toString() : null;
      final index = aspectModeIndexOf(label);
      if (index >= 0) {
        _aspectPinned = true;
        _aspectModeIndex = index;
        if (mounted) setState(() {});
        _persistAspectPin(label);
        await _syncNativeControlState();
      }
    } else if (call.method == 'nativeAspectGlobal') {
      // "Use global" from the same menu: drop the pin and fall back to the
      // device-wide mode, which the Activity was handed in the open payload.
      _aspectPinned = false;
      _aspectModeIndex = resolveAspectModeIndex(playerAspectLabel.value);
      if (mounted) setState(() {});
      _persistAspectPin(null);
      await _syncNativeControlState();
    } else if (call.method == 'resolveAgain') {
      // Inbound re-resolve for a native watchdog that owns playback out of
      // process (iOS's presented controller): Stalker `create_link` URLs carry
      // single-use `play_token`s, so after a portal-side kill the URL the
      // native side is holding is permanently dead and reloading it can never
      // succeed. `_freshLiveStream` already falls back to the original stream
      // when `resolveAgain` is unwired or throws, so this always answers with
      // something playable. `ChannelHandlerOwner`'s wrapper propagates the
      // return value straight back to the platform side.
      final fresh = await _freshLiveStream();
      return <String, Object?>{'url': fresh.url, 'headers': fresh.headers};
    } else if (call.method == 'nativeDiagnostic') {
      // A credential-free note from the native player (Android's
      // `MainActivity.logPlaybackDiagnostic`), recorded in the same exportable
      // log as Dart's own playback lines so a handoff can be read end to end:
      // `fullscreen open decision=…` from the channel list, then what the
      // Activity actually did with it. `_logPlayback` redacts regardless.
      final args = call.arguments;
      if (args is Map) {
        final note = args['note']?.toString();
        if (note != null && note.isNotEmpty) _logPlayback(note);
      }
    } else if (call.method == 'nativePlayback') {
      final args = call.arguments;
      if (args is! Map) return null;
      switch (args['event']) {
        case 'engineFailed':
          _handleIosEngineFailed(args);
        case 'hostVisibility':
          // Authoritative UIApplication/PiP state straight from Swift — the
          // wake signal for a deferred fallback that does not route through
          // Flutter's lifecycle plumbing (see [_handleIosHostVisibility]).
          _handleIosHostVisibility(args);
      }
    } else if (call.method == 'vodEnded') {
      // Android's Activity owns the engine, so this route's own `completed`
      // never fires; the Activity reports the end instead. Dart still owns the
      // auto-advance decision (setting, watched policy, sibling resolve).
      unawaited(_handleVodCompletion(fromNative: true));
    } else if (call.method == 'nativeClosed') {
      // The native Activity reports its final VOD position on exit; persist it
      // as the resume point (live playback sends no args).
      final args = call.arguments;
      final playback = widget.playback;
      if (args is Map) {
        if (playback != null) {
          final positionMs = (args['positionMs'] as num?)?.toInt();
          final durationMs = (args['durationMs'] as num?)?.toInt();
          if (positionMs != null && durationMs != null && durationMs > 0) {
            _recordLearnedMediaDuration(Duration(milliseconds: durationMs));
            // Awaited — the caller (_playMedia) reloads "Continue watching"
            // right after this route pops, so the write must land first. The
            // cursor, not the launch item: a step or auto-advance has already
            // moved the route onto a sibling (or an episode).
            final itemId = _currentVodItem?.id ?? playback.itemId;
            final kind = _currentVodItem?.kind ?? playback.kind;
            await playback.db.savePlaybackPosition(
              playback.sourceId,
              kind,
              itemId,
              position: Duration(milliseconds: positionMs),
              duration: Duration(milliseconds: durationMs),
            );
            // The native player is closing: send its last position now instead
            // of leaving it queued for the debounce/next launch.
            playback.db.requestWatchSync();
          }
        }
        // The native overlay's final favorite state — persist it (awaited, like
        // the position, so the channel list re-read after the pop sees it).
        final favorite = args['favorite'];
        if (favorite is bool && favorite != _favorite) {
          _favorite = favorite;
          await _writeFavorite(favorite);
        }
        // The level/mute the user left the native player in. Android reports
        // the audible level and the mute flag separately, so a muted session
        // keeps the level unmuting should restore.
        final nativeVolume = args['volume'];
        if (nativeVolume is num) {
          final muted = args['muted'];
          playbackAudioSession.recordReported(
            level: nativeVolume.toDouble() * 100,
            muted: muted is bool ? muted : nativeVolume <= 0,
          );
          _logPlayback(
            'audio report close level=${(nativeVolume.toDouble() * 100).toStringAsFixed(0)} '
            'muted=${muted is bool ? muted : nativeVolume <= 0}',
          );
        }
        // The aspect the user left the native overlay in. Persisted the same
        // way a change made on this side is, so the two surfaces cannot end up
        // remembering different modes for one source.
        final aspect = args['aspect'];
        if (aspect is String) {
          final index = aspectModeIndexOf(aspect);
          if (index >= 0 && index != _aspectModeIndex) {
            _aspectModeIndex = index;
            _persistAspectLabel(kAspectModes[index].label);
          }
        }
      }
      await _finishNativePlayback();
    }
  }

  /// The out-of-Flutter native player (Android `HdrPlayerActivity`, iOS
  /// `IptvsPlayerViewController`) closed itself — pop this route so the caller
  /// lands back on the list.
  ///
  /// The one case that must **not** pop is an iOS `engineFailed` fallback: the
  /// controller dismisses itself there too, but Dart has deliberately kept the
  /// route alive and reopened the same content on the embedded mpv surface. The
  /// contract is that Swift sends `engineFailed` *instead of* `nativeClosed`,
  /// so this is belt-and-braces — but honoring a straggler would tear down the
  /// playback the fallback just recovered.
  Future<void> _finishNativePlayback() async {
    debugPrint(
      'iptvs-guide nativeClosed canPop=${Navigator.of(context).canPop()}',
    );
    if ((!Platform.isAndroid && !Platform.isIOS) || !mounted) return;
    if (_iosEngineFallbackStarted) return;
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      setState(() => _nativePlaybackLaunched = false);
    }
  }

  /// One-shot guard for the iOS AVPlayer→mpv runtime fallback. Set the moment
  /// an `engineFailed` event is accepted — *before* the (possibly deferred)
  /// reopen actually runs — so a second failure report, or a straggling
  /// `nativeClosed` from the dismissing controller, can't double-open the
  /// embedded player or pop the route out from under it.
  bool _iosEngineFallbackStarted = false;

  /// An accepted `engineFailed` that has not yet reopened on the embedded mpv
  /// surface, because [decideIosFallbackAction] says nothing of this route is
  /// on screen. Holds the position to resume at (null for live / no useful
  /// position) until a safe window appears.
  bool _iosFallbackPending = false;
  Duration? _iosFallbackPosition;
  DateTime? _iosFallbackDeferredAt;

  /// **Level-triggered** re-evaluation while a fallback is pending. Every other
  /// wake path is edge-triggered (a Flutter lifecycle transition, a native
  /// `hostVisibility` event) and can therefore be *missed* — an edge that never
  /// arrives is indistinguishable from one that arrived before we listened.
  /// A poll cannot miss an edge, and it is also what advances the deferral
  /// clock toward [kIosFallbackSurfaceAfter]. Armed only while pending,
  /// cancelled on run/dispose — bounded by the route, like the VOD
  /// position-persist timer, so it stays out of `ResourceCounters` for the
  /// same reason (docs/player.md "Debug resource counters").
  Timer? _iosFallbackTimer;

  /// True once the pending fallback has put the Retry overlay on screen.
  bool _iosFallbackSurfaced = false;

  /// Last **authoritative** host facts reported by Swift over
  /// `nativePlayback`/`hostVisibility` (and on the `engineFailed` payload
  /// itself). `null` means Swift has never stated them — an absence, never a
  /// veto; see [decideIosFallbackAction].
  bool? _iosHostAppActive;
  bool? _iosHostPipActive;
  bool _lifecycleObserverRegistered = false;

  /// AVPlayer couldn't play this container after all — the cross-language
  /// runtime fallback (docs/ios.md "What routes to which engine"). Swift has
  /// already torn down and dismissed `IptvsPlayerViewController` and sends
  /// this *instead of* `nativeClosed`, because the Dart route must survive to
  /// host the embedded mpv surface.
  ///
  /// Same one-shot / re-resolve / position-capture discipline as
  /// [_maybeEscalateLinuxNative], with one iOS-specific rule: **the reopen only
  /// happens while something of this route can actually be on screen** — see
  /// [decideIosFallbackAction] for the three opinions that gate it and why no
  /// single one of them is trusted alone. Everything cheap and safe happens
  /// here regardless (the one-shot guard, the [IosEngineMemo] write, the
  /// position capture); only the `open()` waits.
  ///
  /// The wait can never dead-end: it is re-evaluated on every Flutter lifecycle
  /// edge, on every native `hostVisibility` event, on a 1 Hz poll, and it puts
  /// a Retry affordance on screen after [kIosFallbackSurfaceAfter].
  ///
  /// Deliberately **synchronous** end to end (the reopen itself is fired off
  /// separately): there is then no `await` window between setting the one-shot
  /// guard and reading the visibility signals, so a lifecycle change can never
  /// land in the middle of the decision.
  void _handleIosEngineFailed(Map<Object?, Object?> args) {
    if (!Platform.isIOS || _iosEngineFallbackStarted) return;
    _iosEngineFallbackStarted = true;
    // AVFoundation error payloads (`AVError`, `NSUnderlyingError`) routinely
    // embed the failing URL, which carries provider credentials — never log
    // this raw.
    final reason = args['reason']?.toString();
    _logPlayback(
      'ios engine failed engine=avPlayer '
      'reason=${reason == null ? 'unknown' : _redactPlayback(reason)} '
      'pipWasActive=${args['pipWasActive'] == true}',
    );
    // Rule 1 of `selectIosEngine`: this content never gets AVPlayer again this
    // session, so a re-entry (zap back, retry) skips straight to mpv instead of
    // replaying the failure. The memo is keyed by the *route's* engine key, which
    // is the identity `selectIosEngine` itself was asked about.
    IosEngineMemo.markMpvOnly(widget.iosEngineKey);
    final positionMs = (args['positionMs'] as num?)?.toInt() ?? 0;
    final position = positionMs > 0 ? Duration(milliseconds: positionMs) : null;
    // The emit-time host snapshot Swift stated on this very payload. Absent
    // keys stay `null` (no opinion) rather than defaulting either way.
    _applyIosHostVisibility(args);
    _iosFallbackPending = true;
    _iosFallbackPosition = position;
    _iosFallbackDeferredAt = DateTime.now();
    _evaluateIosFallback();
  }

  /// Records the authoritative host facts Swift stated on an `engineFailed` or
  /// `hostVisibility` payload. Only explicit booleans are taken — a missing or
  /// wrongly-typed key leaves the previous opinion (or none) in place.
  void _applyIosHostVisibility(Map<Object?, Object?> args) {
    final appActive = args['appActive'];
    if (appActive is bool) _iosHostAppActive = appActive;
    final pipActive = args['pipActive'];
    if (pipActive is bool) _iosHostPipActive = pipActive;
  }

  /// Swift reported that the host application state or PiP state changed. This
  /// is the wake signal that does **not** route through Flutter's lifecycle
  /// plumbing at all, so it still arrives if presenting/dismissing
  /// `.overFullScreen` (or entering PiP) turns out to fire no Flutter
  /// transition — the mapping this design deliberately refuses to depend on.
  void _handleIosHostVisibility(Map<Object?, Object?> args) {
    if (!Platform.isIOS) return;
    _applyIosHostVisibility(args);
    if (!_iosFallbackPending) return;
    _logPlayback(
      'ios host visibility appActive=$_iosHostAppActive '
      'pipActive=$_iosHostPipActive',
    );
    _evaluateIosFallback();
  }

  /// The single decision point for a pending fallback: asks the pure
  /// [decideIosFallbackAction] and acts. Safe to call from any wake path and
  /// any number of times — it is idempotent and no-ops once nothing is pending.
  void _evaluateIosFallback() {
    if (!_iosFallbackPending || !mounted) return;
    final since = _iosFallbackDeferredAt;
    final action = decideIosFallbackAction(
      flutterLifecycle: WidgetsBinding.instance.lifecycleState,
      nativeAppActive: _iosHostAppActive,
      nativePipActive: _iosHostPipActive,
      deferredFor: since == null
          ? Duration.zero
          : DateTime.now().difference(since),
    );
    if (action == IosFallbackAction.run) {
      _runIosFallbackNow();
      return;
    }
    // Still blocked. Arm the poll once (the log rides on the arming so a
    // multi-minute deferral doesn't spam the exportable diagnostics log at
    // 1 Hz), then surface the Retry affordance once the clock runs out.
    if (_iosFallbackTimer == null) {
      _logPlayback(
        'ios engine fallback deferred (host not visible) '
        'flutter=${WidgetsBinding.instance.lifecycleState} '
        'appActive=$_iosHostAppActive pipActive=$_iosHostPipActive',
      );
      _iosFallbackTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _evaluateIosFallback(),
      );
    }
    if (action == IosFallbackAction.surface && !_iosFallbackSurfaced) {
      _iosFallbackSurfaced = true;
      _logPlayback(
        'ios engine fallback still deferred after '
        '${kIosFallbackSurfaceAfter.inSeconds}s — surfacing retry',
      );
      setState(() => _error = kIosFallbackDeferredMessage);
    }
  }

  /// Starts the pending fallback unconditionally. Reached either because
  /// [decideIosFallbackAction] said it is safe, or because the user tapped
  /// Retry on the surfaced overlay — which is the strongest visibility proof
  /// available, since an off-screen route cannot be tapped.
  void _runIosFallbackNow() {
    if (!_iosFallbackPending) return;
    _iosFallbackPending = false;
    _iosFallbackTimer?.cancel();
    _iosFallbackTimer = null;
    _iosFallbackDeferredAt = null;
    _iosFallbackSurfaced = false;
    final position = _iosFallbackPosition;
    _iosFallbackPosition = null;
    _logPlayback('ios engine fallback starting');
    // The reopen is the last recovery this route has, so a throw inside it must
    // land on the visible error/Retry overlay rather than as an unhandled async
    // error behind a black surface. Retry then re-runs `_open`, which by now
    // routes to the embedded surface (`_iosEngine` is mpv).
    unawaited(
      _startIosMpvFallback(position).catchError((Object error) {
        _logPlayback(
          'ios engine fallback failed: ${_redactPlayback(error.toString())}',
        );
        if (mounted) {
          setState(() => _error = "Couldn't restart playback on this device.");
        }
      }),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Boss key / hide-to-tray: the window going hidden must quiet the player
    // just as the channel list quiets its preview, or audio keeps playing
    // behind a window the user cannot see. `_player.pause()` covers the
    // embedded and Windows-native surfaces (both present through this same
    // player); the separate-engine surfaces keep their own idling, so a pause
    // there is a no-op.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _logPlayback('lifecycle ${state.name}: pausing player');
      unawaited(_player.pause());
    }
    // Re-evaluate on *every* transition, not just `resumed`: the deferral is
    // released by a predicate over three signals, and a transition to any of
    // them can be the one that unblocks it.
    if (!_iosFallbackPending) return;
    _evaluateIosFallback();
  }

  /// The boss key / hide-to-tray signal (docs/player.md "System tray icon").
  /// `_player` presents both the embedded and the Windows-native surfaces. Live
  /// is **stopped** — a paused live resumes on a stale buffer and breaks at the
  /// segment boundary — while VOD is paused so it continues from the same frame.
  /// On a separate-engine surface this `_player` is idle, so both are no-ops and
  /// that engine keeps its own idling.
  void _onSilenceRequested() {
    if (_silenced) return;
    _silenced = true;
    if (_isLive) {
      // Stop, not pause: see [_silenced]. This also ends the provider polling.
      _logPlayback('silence requested: stopping live stream');
      unawaited(_player.stop());
      return;
    }
    _logPlayback('silence requested: pausing player');
    unawaited(_player.pause());
  }

  /// The restore-from-tray leg. A live stream was stopped, so it is reopened at
  /// the **live edge** ("Go to live") rather than resumed from a stale buffer;
  /// VOD simply continues from the paused frame.
  void _onResumeRequested() {
    if (!_silenced) return;
    _silenced = false;
    if (_isLive) {
      _logPlayback('resume requested: reopening live at the edge');
      unawaited(_goToLive());
      return;
    }
    _logPlayback('resume requested: playing player');
    unawaited(_player.play());
  }

  /// Reopens the current content on the embedded media_kit/libmpv surface after
  /// AVPlayer failed. Live re-resolves first ([_freshLiveStream]) — a failed
  /// AVPlayer attempt still burned the single-use Stalker `play_token` the URL
  /// carried, so reopening the same locator could never work. VOD reuses the
  /// existing [_pendingEmbeddedResume] seek so it continues where AVPlayer got
  /// to rather than rewinding.
  Future<void> _startIosMpvFallback(Duration? position) async {
    if (!mounted) return;
    setState(() {
      _iosEngine = IosPlaybackEngine.mpv;
      _nativePlaybackLaunched = false;
      _error = null;
    });
    // Force the lazily-built VideoController into existence *before* the mpv
    // option sweep below — its creation sets `vo`/`hwdec` itself, the same
    // ordering the Android embedded fallback in `_open` relies on.
    _ensureEmbeddedController();
    // The dismissing controller released its own `fullscreenPlayer#<uuid>`
    // claim *before* emitting `engineFailed` (the documented ordering in
    // `IptvsPlayerViewController.reportEngineFailed`), so the session is
    // unclaimed at this instant — nothing else will make libmpv audible.
    // Idempotent, so a Retry-driven second pass through here is free.
    await _iosAudioSession.acquire();
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await _configureNativePlayer(platform, null);
      if (_stream.headers.isNotEmpty) {
        await _setNativeHeaderOptions(platform, _stream.headers);
      }
    }
    if (!mounted) return;
    final stream = _isLive ? await _freshLiveStream() : _stream;
    if (!mounted) return;
    // Set before open(): the seek runs off the duration stream once the
    // demuxer reports it (a cold seek right after open lands too early).
    if (!_isLive && position != null && position > Duration.zero) {
      _pendingEmbeddedResume = position;
    }
    _logPlayback(
      'ios engine fallback opening embedded mpv live=$_isLive '
      'resume=${position?.inSeconds ?? 0}s',
    );
    await _applyLiveStreamLavfOption(stream.url);
    await _player.open(
      Media(
        stream.url,
        httpHeaders: stream.headers.isEmpty ? null : stream.headers,
      ),
    );
  }

  Future<void> _finishLinuxNativePlayback(LinuxNativeSession session) async {
    if (_linuxNativeClosing || _linuxNativeSession != session || !mounted) {
      return;
    }
    // The standalone window can be closed directly. Capture its final IPC
    // position before dropping the session reference or the embedded player
    // fallback will have no useful state to persist.
    try {
      await _persistPlaybackPosition(
        completed: _player.state.completed,
        finish: true,
      );
    } catch (error) {
      _logPlayback('warn native Linux position save failed: $error');
    }
    if (!mounted || _linuxNativeSession != session) return;
    await _linuxNativeControlSub?.cancel();
    await _linuxNativePlaybackSub?.cancel();
    if (!mounted || _linuxNativeSession != session) return;
    _linuxNativeControlSub = null;
    _linuxNativePlaybackSub = null;
    _linuxNativeSession = null;
    ResourceCounters.decLinuxNativeSessions();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(_didWindowsHotSwap);
    } else {
      setState(() => _nativePlaybackLaunched = false);
    }
  }

  /// Drives the live reconnect watchdog from the native mpv process's
  /// drop/stall/resume signals. Feeds the same `_buffering` flag the
  /// embedded/Windows watchdog uses, so `_pollLiveReconnect`'s 8s stall
  /// threshold, attempt-scaled backoff, counter reset and "Reconnecting…"
  /// clearing all apply unchanged; a hard drop additionally forces an
  /// immediate first retry (mirroring the embedded error path).
  void _handleLinuxNativePlaybackSignal(LinuxNativePlaybackSignal signal) {
    if (!mounted || _linuxNativeSession == null || _linuxNativeClosing) return;
    switch (signal) {
      case LinuxNativePlaybackSignal.dropped:
        // VOD keeps the terminal-frame contract (no auto-reconnect): mpv's
        // --keep-open holds the last frame; Back exits cleanly.
        if (!_isLive) return;
        _buffering = true;
        if (_silenced) return;
        unawaited(_reconnectLive(force: true, kind: 'ended'));
      case LinuxNativePlaybackSignal.stalled:
        // Initial buffering before the first file-loaded is startup latency,
        // not a mid-play stall — feeding it to the watchdog made slow HLS
        // warmups eat a pointless reload at the 8s threshold.
        if (!_isLive || !_linuxNativeStarted) return;
        _buffering = true;
      case LinuxNativePlaybackSignal.resumed:
        _buffering = false;
        _markLinuxNativeStarted();
    }
  }

  /// First load/playback signal from the native mpv: only now swap this route
  /// to the native-playback build. Until then the route keeps rendering the
  /// adopted (already paused — see _open) preview engine's frozen last frame,
  /// so the handoff shows freeze-frame → native video with no black gap.
  void _markLinuxNativeStarted() {
    if (_linuxNativeStarted || _linuxNativeSession == null) return;
    _linuxNativeStarted = true;
    if (mounted) setState(() => _nativePlaybackLaunched = true);
  }

  /// Launches the standalone native mpv session for [stream] and wires all its
  /// signals (control events, drop/stall/resume reconnect signals, the exit
  /// handler, the blackout deferral, colorimetry probe) plus its resource
  /// counter. Returns true when the session started (this screen now drives it),
  /// false when the native path was unavailable and the caller should fall back
  /// to the embedded surface. Reused by both the direct open ([preferLinuxNative])
  /// and the embedded→native escalation ([_maybeEscalateLinuxNative]).
  /// [resumeOverride] replaces the widget's static resume point when the
  /// caller knows a fresher position (the escalation passes the embedded
  /// player's live position so VOD doesn't rewind by the embedded phase).
  Future<bool> _startLinuxNativeSession(
    StreamInfo stream, {
    Duration? resumeOverride,
  }) async {
    // Settings → Proxy ("Streams: …"). Resolved before the spawn because this
    // path is its own mpv process and takes the route as a launch argument.
    final streamProxy = await _resolveStreamProxy();
    final native = await LinuxNativeSession.start(
      bufferPreset: _bufferPreset,
      httpProxy: streamProxy == null ? null : mpvProxyOptionValue(streamProxy),
      stream: stream,
      title: _title,
      sourceName: _sourceName,
      epgNow: _epgNow,
      epgNext: _epgNext,
      canFavorite: _canFavorite,
      favorite: _favorite,
      liveSynced: _liveSynced,
      aspectLabel: kAspectModes[_aspectModeIndex].label,
      // The native mpv process owns its own audio — start it at the session's
      // level (see [PlaybackAudioSession]) so a mute/lowering survives the
      // embedded→native escalation instead of coming back loud.
      volume: playbackAudioSession.applied,
      resumeFrom: resumeOverride ?? widget.playback?.resumeFrom,
    );
    if (native == null) return false;
    if (!mounted || _linuxNativeClosing) {
      // The route was popped (or teardown began) while mpv was spawning and
      // connecting its IPC socket — a window of several seconds. Adopting the
      // session into a dead State would orphan a fullscreen mpv process:
      // dispose() has already run and saw a null session, and the exit-code
      // handler bails on !mounted without cleaning up. Kill it here instead;
      // the counter was never incremented, so balance holds.
      unawaited(native.dispose());
      return false;
    }
    _linuxNativeSession = native;
    ResourceCounters.incLinuxNativeSessions();
    _linuxNativeClosing = false;
    _linuxNativeControlSub = native.controlEvents.listen(
      _handleLinuxNativeControl,
    );
    // Live auto-reconnect: the embedded/Windows watchdog watches media_kit
    // streams, but here the native mpv process plays and the embedded _player
    // is idle — so drive _buffering (and a fast first retry) off mpv's
    // drop/stall/resume IPC signals instead.
    _linuxNativePlaybackSub = native.playbackEvents.listen(
      _handleLinuxNativePlaybackSignal,
    );
    // Handoff blackout deferral: this route keeps rendering the embedded
    // surface's frozen last frame until the native mpv reports its file
    // loaded/playing — _markLinuxNativeStarted then swaps to the
    // native-playback build, right as mpv's window (created at file load,
    // --force-window=yes) appears already bearing video. A fallback timer
    // covers a native process that never signals.
    _linuxNativeStarted = false;
    unawaited(
      native.exitCode.then((code) {
        _logPlayback(
          'linux native process exited code=$code '
          'instance=${identityHashCode(this)}',
        );
        return _finishLinuxNativePlayback(native);
      }),
    );
    unawaited(
      Future<void>.delayed(const Duration(seconds: 10), () {
        if (mounted && _linuxNativeSession == native) {
          _markLinuxNativeStarted();
        }
      }),
    );
    _logPlayback(
      'native hdr player launched platform=linux backend=${native.backend.name} '
      'mpv=${native.mpvVersionLabel} context=${native.gpuContextLabel} '
      'vo=gpu-next hwdec=auto-safe',
    );
    // Give mpv a moment to open the stream and start decoding before reading
    // back the output colorimetry — video-target-params is only populated once
    // the render pipeline has produced a frame.
    unawaited(
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (!mounted || _linuxNativeSession != native) return;
        unawaited(_probeLinuxNativeHdr(native));
      }),
    );
    return true;
  }

  /// Linux embedded→native escalation, driven off the embedded player's
  /// [VideoParams] stream. The default Linux fullscreen path is embedded
  /// media_kit (seamless, one provider connection); the native mpv window buys
  /// nothing for SDR and nothing at all on X11 (no HDR output there). But a
  /// real PQ/HLG source on Wayland *does* want native mpv's HDR passthrough, so
  /// the first time the embedded player reports HDR colorimetry — and only if
  /// the native path is actually usable ([LinuxNativeSession.nativeLikelyAvailable]
  /// is Wayland-gated) — escalate exactly once: re-resolve fresh (Stalker tokens
  /// are single-use and the embedded engine holds the connection), stop the
  /// embedded playback to free that connection, and launch native. One-shot:
  /// never re-escalates, never de-escalates. Mirrors Android's "default engine,
  /// escalate only when the stream needs it".
  Future<void> _maybeEscalateLinuxNative(VideoParams params) async {
    if (!_usesLinuxNativeSurface) return;
    // Already native (direct open or a prior escalation), or one already
    // resolved/in-flight — nothing to do.
    if (widget.preferLinuxNative) return;
    if (_linuxNativeSession != null || _linuxEscalated || _linuxEscalating) {
      return;
    }
    if (!isHdrColorimetry(
      gamma: params.gamma,
      primaries: params.primaries,
      matrix: params.colormatrix,
    )) {
      return;
    }
    _linuxEscalating = true;
    // Only escalate when the native path can actually run (Wayland + a host mpv
    // >= 0.40). On X11 / below the floor this is false, so we stay embedded.
    if (!await LinuxNativeSession.nativeLikelyAvailable()) {
      _linuxEscalating = false;
      return;
    }
    // Re-check the one-shot guards after the await — a teardown or a competing
    // videoParams event may have raced in.
    if (!mounted || _linuxNativeSession != null || _linuxEscalated) {
      _linuxEscalating = false;
      return;
    }
    _linuxEscalated = true; // one-shot: never re-escalate
    _logPlayback(
      'linux native escalation: PQ/HLG source on Wayland — switching '
      'embedded → native mpv',
    );
    // Fresh resolve: the embedded engine holds the (possibly single-use)
    // connection/token, so native must open a freshly resolved URL.
    final fresh = await _freshLiveStream();
    if (!mounted) {
      _linuxEscalating = false;
      return;
    }
    // Free the provider connection before native opens (single-connection
    // portals refuse a second), then launch native with the fresh stream.
    // For VOD/catch-up, carry the embedded player's actual position across
    // the switch — the widget's resumeFrom predates the embedded phase, and
    // stop() discards the live position.
    final embeddedPosition = _isLive ? null : _player.state.position;
    await _player.stop();
    final started = await _startLinuxNativeSession(
      fresh,
      resumeOverride:
          (embeddedPosition != null && embeddedPosition > Duration.zero)
          ? embeddedPosition
          : null,
    );
    if (!started && mounted) {
      // Native was predicted available but failed to launch — resume embedded
      // playback (honest SDR tone-mapped fallback) rather than leaving a
      // stopped player behind a black surface.
      _logPlayback('linux native escalation failed; staying embedded');
      await _player.open(
        Media(
          fresh.url,
          httpHeaders: fresh.headers.isEmpty ? null : fresh.headers,
        ),
      );
    }
    _linuxEscalating = false;
  }

  /// Windows counterpart of [_maybeEscalateLinuxNative]: an SDR-adopted embedded
  /// open ([preferWindowsEmbedded]) whose stream turns out HDR (PQ/HLG) switches
  /// to the native HWND surface so real D3D11 HDR engages. The ahead-of-time
  /// colorimetry read in `_openLivePlayer` can miss HDR when the preview hadn't
  /// decoded it yet (a cold/fast preview→fullscreen), which otherwise left an
  /// HDR channel stuck on the tone-mapped SDR embedded surface until reopened.
  /// One-shot; unlike Linux this reuses the *same* media_kit player (a `vo`
  /// hot-swap, no fresh resolve) — the cost is a brief mid-playback switch.
  Future<void> _maybeEscalateWindowsNative(VideoParams params) async {
    // Only from the SDR-adopted embedded path. VOD and HDR-native opens never
    // set preferWindowsEmbedded, so they never reach here (already native).
    if (!Platform.isWindows || !widget.preferWindowsEmbedded) return;
    if (_windowsNativeActive || _windowsEscalated || _windowsEscalating) return;
    if (!isHdrColorimetry(
      gamma: params.gamma,
      primaries: params.primaries,
      matrix: params.colormatrix,
    )) {
      return;
    }
    _windowsEscalating = true;
    _windowsEscalated =
        true; // one-shot: never retry, even if the surface fails
    _logPlayback(
      'windows native escalation: PQ/HLG source — switching embedded → '
      'native HWND',
    );
    // Creates the HWND surface *and* the GDI overlay, sets _windowsNativeSurface
    // / _nativePlaybackLaunched, and syncs control state (see
    // _createWindowsNativeHdrSurface / CreateNativeVideoSurface).
    final handle = await _createWindowsNativeHdrSurface();
    if (!mounted) {
      // Route popped mid-escalation: tear the just-created surface down so it
      // isn't orphaned.
      if (handle != null) await _prepareWindowsNativeExit();
      _windowsEscalating = false;
      return;
    }
    if (handle == null) {
      // Surface creation failed — stay on the embedded (tone-mapped SDR) surface
      // rather than leaving a black native overlay.
      _logPlayback(
        'windows native escalation: surface unavailable, staying embedded',
      );
      _windowsEscalating = false;
      return;
    }
    _windowsNativeActive = true;
    // The adopted preview player's video output now lives on the HWND (about to
    // be torn down on exit), so the channel list must discard + restart the
    // preview on return rather than resuming it — the same as a normal native
    // hot-swap.
    _didWindowsHotSwap = true;
    final platform = _player.platform;
    if (platform is NativePlayer) {
      // wid-before-vo hot-swap of the already-playing player (see
      // _configureNativePlayer's ordering note).
      await _configureNativePlayer(platform, handle);
      if (_stream.headers.isNotEmpty) {
        await _setNativeHeaderOptions(platform, _stream.headers);
      }
    }
    if (!mounted) {
      _windowsEscalating = false;
      return;
    }
    _showNativeControls();
    _windowsEscalating = false;
  }

  Future<void> _handleLinuxNativeControl(String command) async {
    final session = _linuxNativeSession;
    if (session == null) return;
    // Same vocabulary as Android's `nativeZap` and the Windows overlay's
    // `nativeControl` — the Lua OSD emits the identical strings.
    final zapCommand = parseZapCommand(command);
    if (zapCommand != null && _handleZapCommand(zapCommand)) return;
    switch (command) {
      case 'back':
        await _exitAndPop();
      case 'playPause':
        // Route through _togglePlayback (not a direct 'cycle pause' send) so
        // the live _liveSynced=false transition and overlay-state push run
        // the same as every other play/pause trigger.
        await _togglePlayback();
      case 'seekBack':
        _seekBy(-10);
      case 'seekForward':
        _seekBy(10);
      case 'mute':
        await session.command(const ['cycle', 'mute']);
      case 'goLive':
        await _goToLive();
      case 'favorite':
        _toggleFavorite();
        await _pushLinuxOverlayState();
      case 'audio':
        await session.command(const ['cycle', 'audio']);
      case 'subtitle':
        await session.command(const ['cycle', 'sub']);
      case 'aspect':
        // Dart owns the label sequence (shared with the Windows overlay via
        // kAspectModes/_aspectModeIndex) so the overlay always shows the mode
        // mpv actually ended up in, rather than mpv cycling its own
        // 'video-aspect-override' values out of step with a hardcoded label.
        _aspectModeIndex = (_aspectModeIndex + 1) % kAspectModes.length;
        final mode = kAspectModes[_aspectModeIndex];
        _persistAspectLabel(mode.label);
        await session.command(['set_property', 'panscan', mode.panscan]);
        // Pushed by every mode, not only Stretch: the cycle has to undo it on
        // the next press.
        await session.command(['set_property', 'keepaspect', mode.keepaspect]);
        await session.command([
          'set_property',
          'video-aspect-override',
          mode.aspect,
        ]);
        _logPlayback('native linux aspect mode=${mode.label}');
        await _pushLinuxOverlayState();
      case 'fullscreen':
        await session.command(const ['cycle', 'fullscreen']);
    }
  }

  void _showNativeControls({bool scheduleHide = true}) {
    if (!_usesWindowsNativeSurface) return;
    if (mounted && !_nativeControlsVisible) {
      setState(() => _nativeControlsVisible = true);
    } else {
      _nativeControlsVisible = true;
    }
    unawaited(
      _nativeHdrPlayer.invokeMethod<bool>('showControls', {
        'visible': true,
        'scheduleHide': scheduleHide,
      }),
    );
  }

  /// Any user input (key or pointer) brings the chrome back.
  ///
  /// This used to only handle the Windows *native* surface, so on every
  /// embedded surface — Linux (the default there), the Windows SDR handoff,
  /// and iOS's mpv path — the whole `CallbackShortcuts` set was a no-op for
  /// visibility. A keyboard-only user could hide the chrome, press Space, and
  /// be left with a paused frame and no way back without a pointer, because
  /// `_scheduleHide` refuses to re-arm while paused. See
  /// [PlayerVideoSurfaceState.revealChrome].
  void _handlePlaybackInput() {
    if (_usesWindowsNativeSurface) {
      _showNativeControls();
      return;
    }
    _embeddedSurfaceKey.currentState?.revealChrome();
  }

  Future<void> _handleNativeControlCommand(String command) async {
    // The long press on the picture (a hold on OK with the chrome down on
    // Windows): leave playback and open the guide on this channel. Handled
    // before the zap vocabulary, which would drop an unknown string.
    if (command == 'epg') {
      await _requestGuide();
      return;
    }
    // The Windows GDI overlay reuses this existing method for the shared zap
    // vocabulary rather than adding a second inbound channel surface — one
    // parser, one meaning, whichever surface sent it.
    final zapCommand = parseZapCommand(command);
    if (zapCommand != null && _handleZapCommand(zapCommand)) {
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('seekPercent:')) {
      final ratio = double.tryParse(command.substring('seekPercent:'.length));
      final duration = _player.state.duration;
      if (ratio != null && duration > Duration.zero) {
        await _player.seek(
          Duration(
            milliseconds: (duration.inMilliseconds * ratio.clamp(0.0, 1.0))
                .round(),
          ),
        );
      }
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('volumePercent:')) {
      final ratio = double.tryParse(command.substring('volumePercent:'.length));
      if (ratio != null) {
        // `setLevel`, not a bare write: dragging a native slider is a user
        // choice, and it has to reach the session or it reverts on the next
        // zap. A non-zero level is also an unmute, which is how the sliders
        // have always worked.
        await playbackAudioSession.setLevel(
          _player.setVolume,
          (ratio.clamp(0.0, 1.0) * 100).roundToDouble(),
        );
      }
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('subtitleTrack:')) {
      final id = command.substring('subtitleTrack:'.length);
      await _selectNativeSubtitleTrack(id);
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('audioTrack:')) {
      final id = command.substring('audioTrack:'.length);
      await _selectNativeAudioTrack(id);
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('speed:')) {
      final rate = double.tryParse(command.substring('speed:'.length));
      if (rate != null) await _player.setRate(rate);
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('menu:')) {
      // The native overlay owns menu open/close state; refresh so the menu it
      // just opened renders the latest track/option list.
      await _syncNativeControlState();
      return;
    }
    if (command.startsWith('digit:')) {
      // Typed numbers on the native surface. They arrive here rather than as
      // real key events because the runner *cannot* forward them: while the
      // video surface holds Windows focus it swallows every key outside its
      // allowlist, and the one raw-key path that would reach Flutter trips the
      // engine's keyboard-intake fail-fast. The command channel is the same
      // route F/PgUp/PgDn/M take, so a number is a first-class player key here
      // exactly as it is on the embedded surface. No `_showNativeControls()`
      // here: this branch only ever runs on a native surface, where the runner
      // has already revealed its HUD on the way in.
      final digit = int.tryParse(command.substring('digit:'.length));
      if (digit != null) {
        // The one command-vocabulary entry point, exactly as the embedded
        // surface's digit binding uses it — so the controller's own guards
        // (quick list open, range, settle) decide what a digit means, and a
        // second route into the entry can't disagree with the first.
        _handleZapInput(ZapCommand(ZapCommandKind.digit, digit));
      }
      return;
    }
    switch (command) {
      case 'back':
        _back();
        break;
      case 'playPause':
        final wasPlaying = _player.state.playing;
        await _togglePlayback();
        if (wasPlaying) _showNativeControls(scheduleHide: false);
        break;
      case 'seekBack':
        _seekBy(-seekStepSeconds.value);
        break;
      case 'seekForward':
        _seekBy(seekStepSeconds.value);
        break;
      case 'muteToggle':
        // Through the session, not `state.volume`: the native surfaces drive a
        // real mpv whose volume event lags or never arrives, so a toggle read
        // off it re-mutes instead of restoring sound. Unmuting also restores
        // the user's own level rather than snapping to 100.
        await playbackAudioSession.toggleMute(_player.setVolume);
        break;
      case 'miniPlayer':
        await _toggleNativeMiniPlayer();
        break;
      case 'fullscreen':
        await _toggleNativeFullscreen();
        break;
      case 'aspect':
        await _cycleNativeAspect();
        break;
      case 'goLive':
        // Live IPTV streams are usually non-seekable ("Cannot seek in this
        // stream"), so reopen the source instead of seeking — reconnecting drops
        // the buffer and resumes at the live edge.
        await _goToLive();
        break;
      case 'info':
        // The native overlay owns the info-panel open state; refresh so it
        // renders with the latest metadata.
        await _syncNativeControlState();
        break;
      case 'favorite':
        // Dart owns the favorites store; toggle it and the trailing sync below
        // pushes the new state back to the overlay star.
        _toggleFavorite();
        break;
      case 'retry':
        // The native error panel's Retry button/OK: the same re-open the Flutter
        // PlayerErrorOverlay's Retry performs (`_open` clears `_error` first).
        await _open();
        break;
      case 'ignore':
        // The native error panel's Ignore: remember this title cannot play here
        // and move on (or close when nothing follows).
        await _ignoreCurrentTitle();
        break;
      case 'show':
        break;
    }
    await _syncNativeControlState();
  }

  // Watchdog: a live stream stuck buffering past the threshold gets reloaded.
  void _pollLiveReconnect() {
    if (!_isLive || !mounted) return;
    // Hidden to the tray: the player is paused and must not be reopened behind
    // the hidden window. Any recovery it needs is deferred to the restore leg.
    if (_silenced) {
      _stalledSinceMs = 0;
      return;
    }
    // A settling zap deliberately stopped the stream and is resolving the
    // next one; reading that as a stall would reconnect the channel the user
    // has just left. Mirrors Kotlin's `resolveGate.inFlight` early return.
    if (_zap?.settling ?? false) {
      _stalledSinceMs = 0;
      return;
    }
    if (!_buffering && !_endedPending) {
      _stalledSinceMs = 0;
      _reconnectAttempt = 0;
      if (_reconnecting) {
        _reconnecting = false;
        _onReconnectingChanged();
      }
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_stalledSinceMs == 0) _stalledSinceMs = now;
    if (shouldReloadStalledLive(
      buffering: _buffering,
      endedPending: _endedPending,
      stalledForMs: now - _stalledSinceMs,
    )) {
      unawaited(
        _reconnectLive(
          force: false,
          kind: _endedPending ? 'ended' : 'buffering',
        ),
      );
    }
  }

  /// Reload the live source to reconnect, with capped backoff between attempts.
  /// [force] (a hard error) skips the stall threshold but still rate-limits.
  /// [kind] mirrors Android's `stallKind` (`ended` / `buffering` / `error`) for
  /// the diagnostics line.
  Future<void> _reconnectLive({required bool force, String kind = 'error'}) async {
    if (!_isLive || !mounted) return;
    // A settling zap has already stopped the stream and is resolving the one the
    // user asked for; reconnecting here would fight it.
    if (_silenced || (_zap?.settling ?? false)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final minGap = reconnectMinGapMs(
      priorAttempts: _reconnectAttempt,
      force: force,
    );
    // Suppressed by the rate limit — deliberately **without** clearing
    // `_endedPending`, so the poll brings this EOF back when the gap elapses.
    if (_lastReconnectMs != 0 && now - _lastReconnectMs < minGap) return;
    // The reload really is firing now; a later EOF sets the level again.
    _endedPending = false;
    // A panel can answer an unavailable channel with a 200 playlist that points
    // at `serve_not_available`, which mpv accepts as a live stream and retries
    // forever (no error event). In a zapping mode, skip the dead channel instead
    // of re-opening it: "stop the current channel early and go to the next".
    final zap = _zap;
    if (zap != null &&
        (zap.autoSwitch.enabled || zap.random) &&
        await _liveManifestUnavailable()) {
      _lastReconnectMs = now; // rate-limit the skip like a reconnect
      _logPlayback(
        'manifest $kUnavailableManifestMarker — zapping to the next channel',
      );
      zap.channelUp();
      return;
    }
    _reconnectAttempt++;
    _lastReconnectMs = now;
    _stalledSinceMs = now;
    _liveSynced = true; // a reconnect reopens at the live edge
    if (!_reconnecting) {
      _reconnecting = true;
      // The zap mask stays up until the new stream produces a frame; a channel
      // that never does would keep the whole playback surface black - and,
      // with it, every control, including the mini bar. Reconnect means "no
      // frame yet", not "hide the chrome": drop the mask so the pinned controls
      // (and Back) are reachable.
      if (_zapBlackout) {
        _zapBlackoutTimer?.cancel();
        _zapBlackoutTimer = null;
        setState(() => _zapBlackout = false);
      }
      _onReconnectingChanged();
    }
    // `kind=` mirrors Android's `stallKind` so one vocabulary reads across
    // both exports, and `ahead=` is how much media was buffered at the moment
    // the decision was taken — without it an export cannot tell a cushion that
    // was never built (a link that can't get ahead, or a provider closing the
    // connection on a timer) from one that was built and then drained, which
    // is the whole question a buffer setting is asked to answer. Durations
    // only; no URL.
    _logPlayback(
      'live reconnect attempt=$_reconnectAttempt force=$force kind=$kind '
      'ahead=${_bufferedAheadMs()}ms',
    );
    try {
      final stream = await _freshLiveStream();
      if (!mounted) return;
      final linuxSession = _linuxNativeSession;
      if (linuxSession != null) {
        // The native mpv process owns playback (the embedded _player is idle),
        // so reload the source in mpv — same live-edge `loadfile replace` as
        // "Go to live", with headers refreshed alongside the (possibly
        // re-resolved) URL.
        await _applyLinuxLiveStreamLavfOption(linuxSession, stream.url);
        await linuxSession.command(
          LinuxNativeSession.buildHeaderFieldsCommand(stream.headers),
        );
        await linuxSession.command(['loadfile', stream.url, 'replace']);
      } else {
        await _applyLiveStreamLavfOption(stream.url);
        await _player.open(
          Media(
            stream.url,
            httpHeaders: stream.headers.isEmpty ? null : stream.headers,
          ),
        );
      }
    } catch (error) {
      _logPlayback('live reconnect failed: ${_redactPlayback('$error')}');
    }
  }

  /// Whether the live stream's HLS manifest marks the channel unavailable.
  ///
  /// Some panels answer an unavailable channel with a 200 and a playlist whose
  /// segment URI is `…?serve_not_available&id=<id>`. mpv accepts that as a live
  /// stream, so no error event fires and it retries the dead URL forever. Probe
  /// the manifest itself and read [kUnavailableManifestMarker]; HLS only, since
  /// a raw TS/MP4 body is not a manifest and could be large. Fails soft — any
  /// transport/parse problem means "assume available", so a probe can never on
  /// its own cause a channel to be skipped.
  Future<bool> _liveManifestUnavailable() async {
    final url = _stream.url;
    if (!looksLikeHlsManifest(url)) return false;
    final headers = _stream.headers;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(Uri.parse(url));
      String? userAgent;
      for (final entry in headers.entries) {
        if (entry.key.toLowerCase() == HttpHeaders.userAgentHeader) {
          userAgent = entry.value;
        } else {
          request.headers.set(entry.key, entry.value);
        }
      }
      if (userAgent != null) {
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      }
      final response = await request.close().timeout(kHttpReadTimeout);
      final body = await readBoundedBytes(
        response,
        contentLength: response.contentLength,
        maximumBytes: 256 * 1024,
        idleTimeout: const Duration(seconds: 8),
        totalTimeout: kHttpReadTimeout,
        workloadName: 'live manifest',
      ).timeout(kHttpReadTimeout);
      return utf8
          .decode(body, allowMalformed: true)
          .contains(kUnavailableManifestMarker);
    } catch (error) {
      _logPlayback('manifest probe failed: ${_redactPlayback('$error')}');
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Milliseconds of media buffered ahead of the playhead on the media_kit
  /// `_player`, or `-1` where that player is idle because a separate engine
  /// owns playback (Android/iOS native, Linux native mpv) and its buffer
  /// numbers describe nothing.
  int _bufferedAheadMs() {
    if (_separateEngineOwnsPlayback || _linuxNativeSession != null) return -1;
    final state = _player.state;
    final ahead = state.buffer - state.position;
    return ahead.isNegative ? 0 : ahead.inMilliseconds;
  }

  /// The stream to use for a live reload: freshly re-resolved when the caller
  /// provided [PlayerScreen.resolveAgain] (Stalker tokens are single-use - see
  /// its doc), the original resolved stream otherwise or on resolve failure.
  Future<StreamInfo> _freshLiveStream() async {
    // Zapping makes "this channel" mutable, so the re-resolve has to follow
    // the channel on screen. A null answer means a zap owns the round trip (or
    // the resolve failed), which collapses to the pre-existing rule: keep the
    // locator we already hold.
    final zap = _zap;
    if (zap != null) {
      try {
        final fresh = await zap.resolveCurrent();
        if (fresh != null) return fresh;
      } catch (error) {
        _logPlayback('re-resolve failed: ${_redactPlayback('$error')}');
      }
      return _stream;
    }
    final resolve = widget.resolveAgain;
    if (resolve == null) return _stream;
    try {
      final fresh = await resolve();
      if (fresh != null) return fresh;
    } catch (error) {
      _logPlayback('re-resolve failed: ${_redactPlayback('$error')}');
    }
    return _stream;
  }

  void _onReconnectingChanged() {
    if (_usesWindowsNativeSurface) {
      if (_reconnecting) _showNativeControls(scheduleHide: false);
      unawaited(_syncNativeControlState());
    } else if (_linuxNativeSession != null) {
      // The native mpv overlay draws its own "Reconnecting…" chip from the
      // pushed state; the embedded Flutter chip (below) is hidden behind the
      // mpv window on this path.
      unawaited(_pushLinuxOverlayState());
    } else if (mounted) {
      setState(() {});
    }
  }

  /// Pushes the current overlay state to the native mpv Lua overlay, including
  /// the live-reconnect indicator. Centralises the (otherwise repeated) full
  /// `updateOverlayState` argument list for the state the reconnect watchdog
  /// mutates.
  Future<void> _pushLinuxOverlayState() async {
    final session = _linuxNativeSession;
    if (session == null) return;
    await session.updateOverlayState(
      title: _title,
      sourceName: _sourceName,
      epgNow: _epgNow,
      epgNext: _epgNext,
      canFavorite: _canFavorite,
      favorite: _favorite,
      isLive: _isLive,
      liveSynced: _liveSynced,
      aspectLabel: kAspectModes[_aspectModeIndex].label,
      reconnecting: _reconnecting,
      hdr10Plus: _hdr10Plus,
      zap: _zapOverlayPayload(),
      quickList: _quickListOverlayPayload(),
    );
  }

  // Coalesces continuous-stream control-state syncs (see initState) to 2 Hz.
  // Note the native overlay auto-hides on its own timer without telling Dart,
  // so visibility can't gate this — the throttle alone does the work. Any
  // user action syncs directly, so the overlay never reappears stale.
  Timer? _controlSyncThrottle;

  void _requestControlSync() {
    // Windows-only on purpose, unlike [_syncNativeControlState]: this throttle
    // exists for the *continuous* position/duration/volume streams, and those
    // only mean anything where Dart's `_player` is the transport authority. On
    // iOS the presented controller owns them and the idle `_player` would just
    // ship zeros the controller correctly ignores.
    if (!Platform.isWindows || _windowsNativeSurface == null) return;
    if (_controlSyncThrottle?.isActive ?? false) return;
    _controlSyncThrottle = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      unawaited(_syncNativeControlState());
    });
  }

  /// True while an **out-of-Flutter** overlay is being driven from Dart and so
  /// wants `setControlState` pushes: the Windows GDI overlay (once its HWND
  /// exists) and the presented iOS `IptvsPlayerViewController` (once it owns
  /// playback). Android's Activity is deliberately absent — it is seeded from
  /// the `open` Intent extras and has no inbound control-state channel.
  bool get _drivesNativeControlState =>
      (Platform.isWindows && _windowsNativeSurface != null) ||
      (Platform.isIOS && _usesIosAvPlayer && _nativePlaybackLaunched);

  /// The half of the control state that is **presentation only** — what the
  /// stream *is*, not where playback has got to.
  ///
  /// This is everything the iOS controller reads (`applyControlState` ignores
  /// position/duration/playing/track lists by design), and it is the correct
  /// split rather than a convenience one: while a native engine owns playback
  /// the embedded `_player` sits idle reporting zeros — the same reason
  /// [_persistPlaybackPosition] is a no-op there — so pushing Dart's transport
  /// state would rewrite the lock screen with a stopped player's truth.
  Map<String, Object?> _presentationControlState() => {
    'title': _title,
    if (_sourceName != null) 'sourceName': _sourceName,
    // Always sent, empty included: the Windows GDI top bar keeps whatever this
    // key last said, so a live route that *omits* it can leave the previous
    // film's synopsis under a live channel's title. Empty is the explicit
    // "nothing to draw" (the block is gated on `!is_live` too).
    'description': _vodDescription ?? '',
    ..._epgPayload(),
    'isLive': _isLive,
    'liveSynced': _liveSynced,
    'canFavorite': _canFavorite,
    'isFavorite': _favorite,
    'reconnecting': _reconnecting,
    // The Windows GDI overlay draws a centred "Loading…" pill from this while
    // the native video HWND has no picture. On that surface the video is a child
    // window *above* the Flutter layer, so a Flutter spinner would be invisible —
    // the reported symptom was a plain black screen with no progress. A
    // reconnect owns its own badge, and a known error is not "loading".
    'loading': _buffering && !_reconnecting && _error == null,
    // The native error panel (Windows GDI) — the Flutter PlayerErrorOverlay is
    // hidden behind the native video HWND there. Already redacted when set.
    'error': ?_error,
    // The Windows GDI overlay has no open-time payload to read: its whole
    // picture of the stream is [NativeControlState], filled by this push. So
    // these two ride here rather than only on `open`, or Windows would keep
    // drawing both regardless of the setting. iOS ignores them in
    // `applyControlState` (it takes them from `open`) — which is harmless and
    // keeps the two paths in agreement about the same two names.
    'showClock': showPlayerClock.value,
    'showPlaybackTimes': showPlaybackTimes.value,
    // The Windows GDI overlay's persistent HUD draws the top-left name/title
    // pill from this, exactly as the shared Flutter overlay's `_persistentHud`
    // gates it. Android/iOS ignore it (they have no such HUD element).
    'showChannelName': showChannelName.value,
    // Rides with them for the same reason: the Windows GDI overlay labels its
    // `-N`/`+N` transport buttons (and steps them) from this, and it has no
    // open-time payload to read. Sent on `open` too, so a surface seeded once
    // there is never left on a stale step.
    'seekStepSeconds': seekStepSeconds.value,
    // The comma list of hidden optional controls (`PlayerControl.storageName`).
    // Android/iOS read it once from the open payload; Windows has no open
    // payload and needs it on every push so its GDI bar hides the same buttons.
    'hiddenControls': playerControlsPrefs.value.wireValue,
  };

  Future<void> _syncNativeControlState() async {
    if (!_drivesNativeControlState) return;
    try {
      await _nativeHdrPlayer.invokeMethod<bool>('setControlState', {
        ..._presentationControlState(),
        // Windows only: there the native HWND renders *this* `_player` (mpv via
        // a `vo` swap), so Dart genuinely is the transport authority. On iOS the
        // presented controller's own `AvPlayerEngine` is, and these keys would
        // be both wrong and ignored.
        if (Platform.isWindows) ...{
          'playing': _player.state.playing,
          'fullscreen': _isNativeFullscreen,
          'positionMs': _player.state.position.inMilliseconds.toDouble(),
          'durationMs': _player.state.duration.inMilliseconds.toDouble(),
          'volume': _player.state.volume,
          'selectedSubtitleId': _player.state.track.subtitle.id,
          'subtitleTracks': _nativeSubtitleTrackPayload(),
          'selectedAudioId': _player.state.track.audio.id,
          'audioTracks': _nativeAudioTrackPayload(),
          'selectedSpeedId': _speedId(_player.state.rate),
          'speedOptions': _speedOptionPayload(),
          'aspectLabel': kAspectModes[_aspectModeIndex].label,
          // Windows' GDI overlay owns its own key ring and has to decide
          // synchronously whether an arrow belongs to zapping
          // (`windows/runner/zap_key_policy.h`). Without this it would claim
          // the arrows on any *live* route — including one opened with no zap
          // controller, such as the EPG grid's own play path — where Dart
          // declines the command and the key becomes dead instead of
          // revealing the chrome.
          'zapEnabled': widget.zap != null,
          // Whether the previous/next pair should be drawn at all. **This**, not
          // `zapEnabled`, is what the Windows GDI overlay gates the two transport
          // buttons on: the pair serves live zapping and VOD stepping alike, and
          // the route decides which (see `_canStepEntry`). An older native build
          // ignores the key, so VOD there simply has no buttons - fail closed.
          'stepEnabled': _canStepEntry,
          ..._streamInfoPayload(),
        },
      });
    } catch (error) {
      // Platform error text can embed a locator — never log it raw.
      _logPlayback('native control state failed: ${_redactPlayback('$error')}');
    }
  }

  Future<void> _selectNativeSubtitleTrack(String id) async {
    final tracks = _nativeSubtitleTracks();
    SubtitleTrack? selected;
    for (final track in tracks) {
      if (track.id == id) {
        selected = track;
        break;
      }
    }
    if (selected == null) return;
    _logPlayback(
      'native subtitle select id=${selected.id} '
      'label=${_subtitleTrackLabel(selected)}',
    );
    await _player.setSubtitleTrack(selected);
    final platform = _player.platform;
    if (platform is NativePlayer) {
      final properties = selected.id == 'no'
          ? const <String, String>{
              'sid': 'no',
              'secondary-sid': 'no',
              'sub-visibility': 'no',
            }
          : <String, String>{
              if (selected.id == 'auto') 'sid': 'auto',
              if (int.tryParse(selected.id) != null) 'sid': selected.id,
              'sub-visibility': 'yes',
              'sub-ass': 'yes',
              'sub-use-margins': 'no',
            };
      for (final entry in properties.entries) {
        try {
          await platform.setProperty(entry.key, entry.value);
        } catch (error) {
          _logPlayback(
            'warn mpv subtitle option ${entry.key}=${entry.value} failed: '
            '$error',
          );
        }
      }
    }
  }

  List<Map<String, String>> _nativeSubtitleTrackPayload() {
    final tracks = _nativeSubtitleTracks();
    // Only surface the subtitles button when there is something to pick beyond
    // the Auto/Off defaults (e.g. most live IPTV has none).
    final hasReal = tracks.any(
      (track) => track.id != 'auto' && track.id != 'no',
    );
    if (!hasReal) return const [];
    return tracks
        .map((track) => {'id': track.id, 'label': _subtitleTrackLabel(track)})
        .toList(growable: false);
  }

  List<AudioTrack> _nativeAudioTracks() {
    return _player.state.tracks.audio
        .where((track) => track.id != 'auto' && track.id != 'no')
        .toList();
  }

  List<Map<String, String>> _nativeAudioTrackPayload() {
    final tracks = _nativeAudioTracks();
    // Switching is only meaningful with at least two real tracks.
    if (tracks.length < 2) return const [];
    return tracks
        .map((track) => {'id': track.id, 'label': _audioTrackLabel(track)})
        .toList(growable: false);
  }

  String _audioTrackLabel(AudioTrack track) {
    final parts = <String>[];
    final language = track.language?.trim();
    if (language != null && language.isNotEmpty) {
      parts.add(language.toUpperCase());
    }
    final title = track.title?.trim();
    if (title != null && title.isNotEmpty) parts.add(title);
    final codec = _codecLabel(track.codec);
    if (codec.isNotEmpty) parts.add(codec);
    final channels = _channelsLabel(track);
    if (channels.isNotEmpty) parts.add(channels);
    if (parts.isEmpty) return 'Audio ${track.id}';
    return parts.join(' · ');
  }

  Future<void> _selectNativeAudioTrack(String id) async {
    AudioTrack? selected;
    for (final track in _nativeAudioTracks()) {
      if (track.id == id) {
        selected = track;
        break;
      }
    }
    if (selected == null) return;
    _logPlayback(
      'native audio select id=${selected.id} '
      'label=${_audioTrackLabel(selected)}',
    );
    await _player.setAudioTrack(selected);
  }

  String _speedId(double rate) => rate.toStringAsFixed(2);

  String _speedLabel(double rate) {
    if (rate == 1.0) return 'Normal (1.0×)';
    final text = rate == rate.roundToDouble()
        ? rate.toStringAsFixed(1)
        : rate.toString();
    return '$text×';
  }

  List<Map<String, String>> _speedOptionPayload() {
    if (_isLive) return const [];
    return _speedOptions
        .map((rate) => {'id': _speedId(rate), 'label': _speedLabel(rate)})
        .toList(growable: false);
  }

  Future<void> _cycleNativeAspect() async {
    _aspectModeIndex = (_aspectModeIndex + 1) % kAspectModes.length;
    _persistAspectLabel(kAspectModes[_aspectModeIndex].label);
    // The embedded overlay reads its `aspectLabel` from this index through
    // `PlayerScreen.build`, and `_syncNativeControlState()` below is a no-op
    // off the native surfaces — so without an explicit rebuild the new text
    // chip kept rendering the *previous* mode while the picture changed under
    // it. A control that lies about its own state is worse than the bare icon
    // it replaced. (The Linux-native branch is unaffected; it pushes the label
    // over IPC.)
    if (mounted) setState(() {});
    await _applyAspect(kAspectModes[_aspectModeIndex]);
    await _syncNativeControlState();
  }

  /// A long-press menu choice: pin [label] to this item, or null to follow the
  /// device-wide mode again.
  Future<void> _pinAspect(String? label) async {
    if (label == null) {
      _aspectPinned = false;
      _aspectModeIndex = resolveAspectModeIndex(playerAspectLabel.value);
    } else {
      final index = aspectModeIndexOf(label);
      if (index < 0) return;
      _aspectPinned = true;
      _aspectModeIndex = index;
    }
    await widget.onAspectPinned?.call(label, _aspectPinKey);
    if (mounted) setState(() {});
    await _applyAspect(kAspectModes[_aspectModeIndex]);
    await _syncNativeControlState();
  }

  Future<void> _applyAspect(AspectMode mode) async {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      final properties = <String, String>{
        'panscan': mode.panscan,
        'video-aspect-override': mode.aspect,
        // Restored explicitly by every mode, not just set by Stretch: the modes
        // are cycled, so leaving Stretch has to undo it on the next press.
        'keepaspect': mode.keepaspect,
      };
      for (final entry in properties.entries) {
        try {
          await platform.setProperty(entry.key, entry.value);
        } catch (error) {
          _logPlayback('warn mpv aspect ${entry.key} failed: $error');
        }
      }
    }
    _logPlayback('native aspect mode=${mode.label}');
  }

  // The selected track often reads as the `auto` placeholder (null codec/fps)
  // even while a concrete track is playing, so fall back to the first real
  // track for the info panel's codec/fps/channels.
  VideoTrack _infoVideoTrack() {
    final selected = _player.state.track.video;
    if (selected.codec != null || selected.fps != null) return selected;
    for (final track in _player.state.tracks.video) {
      if (track.id != 'auto' && track.id != 'no') return track;
    }
    return selected;
  }

  AudioTrack _infoAudioTrack() {
    final selected = _player.state.track.audio;
    if (selected.codec != null || selected.channels != null) return selected;
    for (final track in _player.state.tracks.audio) {
      if (track.id != 'auto' && track.id != 'no') return track;
    }
    return selected;
  }

  // Live EPG now/next snapshot for the native overlays. Epoch values are passed
  // as doubles (ms) so they survive the MethodChannel without int32 truncation.
  Map<String, Object?> _epgPayload() {
    final now = _epgNow;
    final next = _epgNext;
    return {
      if (now != null) ...{
        'epgNowTitle': now.title,
        'epgNowStartMs': now.start.millisecondsSinceEpoch.toDouble(),
        'epgNowStopMs': now.stop.millisecondsSinceEpoch.toDouble(),
        if (now.description != null && now.description!.isNotEmpty)
          'epgNowDesc': now.description,
      },
      if (next != null) ...{
        'epgNextTitle': next.title,
        'epgNextStartMs': next.start.millisecondsSinceEpoch.toDouble(),
        'epgNextStopMs': next.stop.millisecondsSinceEpoch.toDouble(),
      },
    };
  }

  Map<String, Object?> _streamInfoPayload() {
    final params = _player.state.videoParams;
    final video = _infoVideoTrack();
    final audio = _infoAudioTrack();
    return {
      'videoWidth': params.w ?? video.w ?? 0,
      'videoHeight': params.h ?? video.h ?? 0,
      'fps': video.fps ?? 0.0,
      'dynamicRange': _dynamicRangeLabel(params),
      'videoCodec': _codecLabel(video.codec),
      'audioCodec': _codecLabel(audio.codec),
      'audioChannels': _channelsLabel(audio),
    };
  }

  String _dynamicRangeLabel(VideoParams params) => _dynamicRangeLabelFrom(
    gamma: params.gamma,
    primaries: params.primaries,
    matrix: params.colormatrix,
  );

  /// Shared by [_dynamicRangeLabel] (embedded/Windows, from media_kit's
  /// [VideoParams]) and [_probeLinuxNativeHdr] (native Linux, from
  /// [LinuxHdrColorimetry] read over mpv's own IPC socket) — same label
  /// vocabulary, same PQ/HLG/BT.2020/Dolby Vision precedence either way.
  /// Delegates to the pure top-level [dynamicRangeLabelFrom], threading this
  /// screen's live [_hdr10Plus] state so both PQ variants render correctly.
  String _dynamicRangeLabelFrom({
    String? gamma,
    String? primaries,
    String? matrix,
  }) => dynamicRangeLabelFrom(
    gamma: gamma,
    primaries: primaries,
    matrix: matrix,
    hdr10Plus: _hdr10Plus,
  );

  /// Best-effort HDR10+ detection for the Windows/embedded mpv path (see
  /// [_hdr10Plus]). The native Linux path is probed separately by
  /// [_probeLinuxNativeHdr] — the native mpv process is a different OS
  /// process from the embedded [_player], so its video params never reach
  /// `_player.stream.videoParams` in the first place.
  ///
  /// mpv exposes no "has HDR10+" flag, so we read the ST2094-40 per-scene
  /// dynamic-metadata sub-properties. These are non-zero only when the stream
  /// actually carries dynamic metadata and — unlike `max-pq-y`/`sig-peak` — are
  /// not synthesised by `hdr-compute-peak`, so they don't false-positive on plain
  /// HDR10. Any missing property / error leaves us at "HDR10 · PQ".
  Future<void> _probeHdr10Plus(VideoParams params) async {
    if (!Platform.isWindows && !Platform.isLinux) return;
    if (_linuxNativeSession != null) return;
    final gamma = params.gamma?.toLowerCase() ?? '';
    if (!gamma.contains('pq')) {
      // Not PQ -> can't be HDR10+. Clear any stale detection from a prior stream.
      _hdr10Plus = false;
      return;
    }
    if (_hdr10Plus || _probingHdr10Plus) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    _probingHdr10Plus = true;
    try {
      for (final prop in const [
        'video-params/scene-max-r',
        'video-params/scene-max-g',
        'video-params/scene-max-b',
        'video-params/scene-avg',
      ]) {
        final raw = (await platform.getProperty(prop)).trim();
        final value = double.tryParse(raw);
        if (value != null && value > 0) {
          _hdr10Plus = true;
          _logPlayback('hdr10+ detected via $prop=$value');
          unawaited(_syncNativeControlState());
          // The embedded Linux overlay reads the label through
          // _dynamicRangeLabel — rebuild so the badge upgrades immediately
          // instead of on its next scheduled refresh.
          if (mounted) setState(() {});
          break;
        }
      }
    } catch (_) {
      // Property unavailable on this mpv build -> stay at HDR10 (conservative).
    } finally {
      _probingHdr10Plus = false;
    }
  }

  /// Native-Linux counterpart to [_probeHdr10Plus]. Called once, shortly
  /// after [LinuxNativeSession.start] launches, since there's no equivalent
  /// of media_kit's `videoParams` stream to trigger on: the native mpv
  /// process is a separate OS process, so its output never reaches the
  /// embedded [_player]. Reads the output colorimetry over the session's own
  /// IPC socket (preferring the post-render `video-target-params`, so a
  /// tone-mapped-to-SDR stream is reported honestly) and logs it to
  /// diagnostics either way, so exported logs show whether HDR actually
  /// engaged — then upgrades PQ to HDR10+ if real ST2094-40 scene metadata is
  /// present, mirroring the Windows heuristic in [_probeHdr10Plus].
  Future<void> _probeLinuxNativeHdr(LinuxNativeSession session) async {
    if (_linuxNativeSession != session) return;
    final colorimetry = await session.hdrColorimetry();
    if (_linuxNativeSession != session) return;
    final dynamicRange = _dynamicRangeLabelFrom(
      gamma: colorimetry.gamma,
      primaries: colorimetry.primaries,
      matrix: colorimetry.colormatrix,
    );
    _logPlayback(
      'linux native colorimetry gamma=${colorimetry.gamma} '
      'primaries=${colorimetry.primaries} sigPeak=${colorimetry.sigPeak} '
      'dynamicRange=$dynamicRange',
    );
    final gamma = colorimetry.gamma?.toLowerCase() ?? '';
    if (gamma.contains('pq') && colorimetry.hasHdr10PlusMetadata) {
      _hdr10Plus = true;
      _logPlayback('hdr10+ detected via video-target-params scene metadata');
      // The Lua badge can't read scene metadata itself — ship the upgrade to
      // the overlay now that it's known.
      await _pushLinuxOverlayState();
    }
  }

  String _codecLabel(String? codec) {
    if (codec == null || codec.trim().isEmpty) return '';
    switch (codec.toLowerCase()) {
      case 'hevc':
        return 'HEVC';
      case 'h264':
        return 'H.264';
      case 'mpeg2video':
        return 'MPEG-2';
      case 'av1':
        return 'AV1';
      case 'vp9':
        return 'VP9';
      case 'eac3':
        return 'E-AC3';
      case 'ac3':
        return 'AC3';
      case 'aac':
        return 'AAC';
      case 'mp3':
        return 'MP3';
      default:
        return codec.toUpperCase();
    }
  }

  String _channelsLabel(AudioTrack track) {
    final channels = track.channels?.trim();
    if (channels != null && channels.isNotEmpty) return channels;
    final count = track.audiochannels ?? track.channelscount;
    if (count != null && count > 0) {
      if (count == 1) return 'Mono';
      if (count == 2) return 'Stereo';
      return '$count ch';
    }
    return '';
  }

  List<SubtitleTrack> _nativeSubtitleTracks() {
    final external = _stream.subtitles.map(
      (subtitle) => SubtitleTrack.uri(
        subtitle.url,
        title: subtitle.label,
        language: subtitle.language,
      ),
    );
    final real = _player.state.tracks.subtitle
        .where((track) => track.id != 'auto' && track.id != 'no')
        .toList();
    final seen = <String>{'auto', 'no'};
    final merged = <SubtitleTrack>[SubtitleTrack.auto(), SubtitleTrack.no()];
    for (final track in [...external, ...real]) {
      if (seen.add(track.id)) merged.add(track);
    }
    return merged;
  }

  String _subtitleTrackLabel(SubtitleTrack track) {
    if (track.id == 'auto') return 'Auto';
    if (track.id == 'no') return 'Off';
    final title = track.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    final language = track.language?.trim();
    if (language != null && language.isNotEmpty) return language.toUpperCase();
    return 'Subtitle ${track.id}';
  }

  Widget _playbackSurface() {
    // Transparent while the adopted-handoff Activity launches/plays — the
    // route below (channel list + frozen preview frame) shows through instead
    // of a black flash.
    if (_transparentHandoff) return const SizedBox.expand();
    // Order matters: the native check comes first so the happy path never
    // *reads* `_controller` — reading it is what constructs it (see the field's
    // doc comment). Only once the embedded surface is genuinely going to render
    // do we pay for a VideoController.
    if (_nativePlaybackLaunched) return _nativePlaybackOverlay();
    if (_controller == null) return _nativePlaybackOverlay();
    return PlayerVideoSurface(
      videoFit: kAspectModes[_aspectModeIndex].fit,
      key: _embeddedSurfaceKey,
      player: _player,
      controller: _controller,
      title: _title,
      channelNumber: _zap?.playing.number,
      sourceName: _sourceName,
      aspectLabel: kAspectModes[_aspectModeIndex].label,
      aspectPinned: _aspectPinned,
      // Windows fullscreen is a window operation the runner owns; media_kit's
      // own toggle is inert here. See [_toggleFullscreenForCurrentSurface].
      onRequestFullscreen: (Platform.isWindows || Platform.isLinux)
          ? () => unawaited(_toggleFullscreenForCurrentSurface())
          : null,
      epgNow: _epgNow,
      epgNext: _epgNext,
      isLive: _isLive,
      canFavorite: _canFavorite,
      favorite: _favorite,
      liveSynced: _liveSynced,
      fullscreen: _windowFullscreen,
      miniReturnFullscreen: _miniReturnFullscreen,
      zap: _zapBannerState(),
      quickList: _quickListState(),
      zapEnabled: _zapEnabled,
      onOpenQuickList: _zapEnabled ? _toggleQuickList : null,
      // **No guide handover from the mini-player.** There the picture is the
      // window's drag handle, so a hold on it means "pick the window up" — and
      // handing the session over to the guide mid-drag closed the player and
      // left the drag broken (reported). The mini bar has no guide button
      // either, so nothing is lost: restore the player to get the guide back.
      onOpenGuide: _zapEnabled && !_isNativeMiniPlayer ? _requestGuide : null,
      onZapRandom: _zapEnabled ? () => _zap?.toggleRandom() : null,
      onZapAuto: _zapEnabled
          ? () => _handleZapInput(const ZapCommand(ZapCommandKind.autoSwitch))
          : null,
      onQuickListCommand: _zapEnabled ? _handleQuickListPointerCommand : null,
      onPreviousEntry: _canStepEntry ? _stepPreviousEntry : null,
      onNextEntry: _canStepEntry ? _stepNextEntry : null,
      dynamicRangeLabel: _dynamicRangeLabel,
      onBack: _back,
      onToggleFavorite: _toggleFavorite,
      onPlayPause: _togglePlayback,
      onGoLive: _goToLive,
      onCycleAspect: _cycleNativeAspect,
      onPinAspect: _pinAspect,
      // The compact bar is Flutter-drawn only where the video is Flutter too;
      // the native surface keeps its GDI bar (and this subtree isn't mounted
      // there).
      miniPlayer: _isNativeMiniPlayer && !_usesWindowsNativeSurface,
      onToggleMiniPlayer: Platform.isWindows
          ? () => unawaited(_toggleNativeMiniPlayer())
          : null,
      onCloseApp: Platform.isWindows ? () => unawaited(_closeWindow()) : null,
      pinnedChrome: _reconnecting,
    );
  }

  Future<void> _goToLive() async {
    if (!_isLive) return;
    // An explicit jump to the live edge is the reload a pending EOF was
    // waiting for; letting it stand would reconnect again a tick later.
    _endedPending = false;
    final stream = await _freshLiveStream();
    if (!mounted) return;
    if (_linuxNativeSession != null) {
      final session = _linuxNativeSession!;
      await _applyLinuxLiveStreamLavfOption(session, stream.url);
      await session.command(
        LinuxNativeSession.buildHeaderFieldsCommand(stream.headers),
      );
      await session.command(['loadfile', stream.url, 'replace']);
      if (mounted) setState(() => _liveSynced = true);
      await _pushLinuxOverlayState();
      return;
    }
    await _applyLiveStreamLavfOption(stream.url);
    await _player.open(
      Media(
        stream.url,
        httpHeaders: stream.headers.isEmpty ? null : stream.headers,
      ),
    );
    if (mounted) setState(() => _liveSynced = true);
  }

  /// Whether the zap controller can take a number on this route at all.
  ///
  /// Read at key time, not bound once: a surface can escalate to a separate
  /// engine mid-session (the Linux embedded→native switch, the Windows SDR→HDR
  /// hot swap), and that engine owns its own window and its own keys — so a
  /// number typed there could never be resolved by this route.
  bool get _numberEntryLive => _numberEntry != null && _isLive;

  /// Whether a *confirm* can reach this route.
  ///
  /// Digits arrive on a separate engine too — the Windows runner forwards them
  /// as a `digit:N` command because it cannot hand raw keys to Flutter while its
  /// video surface holds focus (see `_handleCommand`), so the chip is honest
  /// there — but OK/Enter on such a surface is the native overlay's own. A
  /// half-typed number there can therefore be shown, not taken.
  bool get _numberEntryConfirmable =>
      _numberEntryLive && !_separateEngineOwnsPlayback;

  /// Confirms a half-typed number on the confirm keys. Returns whether it took
  /// the press, so a caller can fall through to its own meaning for the key
  /// when there is no number being typed.
  bool _commitNumberIfActive() {
    final entry = _numberEntry;
    if (entry == null || !entry.isActive) return false;
    if (!_numberEntryConfirmable) {
      entry.clear();
      return false;
    }
    entry.commit();
    return true;
  }

  /// The chip while a number is being typed, or nothing when there is nothing to
  /// say — which includes "this surface can't act on a number" (see
  /// [_numberEntryLive]).
  ///
  /// The [ListenableBuilder] is mounted **unconditionally** and the
  /// `isActive` test lives *inside* it, exactly as `_withDigitEntryChip` does
  /// for the list. Returning `null` from here while inactive put the only
  /// listener to [entry] behind that same null, so nothing was subscribed when
  /// the first digit arrived and `appendDigit` had nobody to notify: the chip
  /// could not appear on this surface at all, however correct the number was.
  /// The list's chip worked because it never had that shape.
  Widget _numberEntryChip() {
    final entry = _numberEntry;
    if (entry == null || !_numberEntryLive) return const SizedBox.shrink();
    return Positioned(
      top: 8,
      right: 16,
      child: ListenableBuilder(
        listenable: entry,
        builder: (context, _) => entry.isActive
            ? ChannelNumberChip(
                digits: entry.digits,
                matchLabel: entry.matchLabel,
                matched: entry.match != null,
              )
            : const SizedBox.shrink(),
      ),
    );
  }

  Future<void> _togglePlayback() async {
    if (_linuxNativeSession != null) {
      final session = _linuxNativeSession!;
      // Mirror the embedded branch below: pausing a synced live stream drops
      // sync, so the overlay's "Go to live" affordance and LIVE pill greying
      // must follow. The native session has no local mirror of mpv's
      // playing/paused state, so ask mpv directly (before toggling) rather
      // than guessing.
      if (_isLive && _liveSynced) {
        final paused = await session.getPropertyBool('pause');
        if (paused == false && mounted) {
          setState(() => _liveSynced = false);
        }
      }
      await session.command(const ['cycle', 'pause']);
      if (_isLive) await _pushLinuxOverlayState();
      return;
    }
    if (_isLive && _player.state.playing && mounted) {
      setState(() => _liveSynced = false);
    }
    await _player.playOrPause();
  }

  /// Re-applies the URL-dependent live `stream-lavf-o` before opening [url].
  ///
  /// The base live tuning is applied once per surface, but `reconnect_at_eof`
  /// has to follow the URL: an HLS manifest is finite and must not get it,
  /// while a raw TS provider that closes each response at a chunk boundary
  /// needs it to keep the demuxer alive. A zap can cross those two shapes on
  /// the same player, so every reopen path re-applies the value instead of
  /// assuming the first open still describes the stream.
  Future<void> _applyLiveStreamLavfOption(String url) async {
    if (!_isLive) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty('stream-lavf-o', liveStreamLavfOForUrl(url));
    } catch (error) {
      _logPlayback('warn mpv stream-lavf-o failed: $error');
    }
  }

  /// Linux-native counterpart of [_applyLiveStreamLavfOption]: the embedded
  /// `_player` is idle there, so the option has to reach the mpv process.
  Future<void> _applyLinuxLiveStreamLavfOption(
    LinuxNativeSession session,
    String url,
  ) async {
    if (!_isLive) return;
    await session.command([
      'set_property',
      'stream-lavf-o',
      liveStreamLavfOForUrl(url),
    ]);
  }

  Future<void> _configureNativePlayer(
    NativePlayer platform,
    int? nativeWindowHandle,
  ) async {
    // Layered over the base options rather than replacing them: the preset
    // only carries cache depth, and `normal` carries nothing at all so an
    // untouched source runs mpv's own defaults exactly as before.
    final bufferOptions = mpvBufferOptions(_bufferPreset);
    final options = _isLive
        ? {...liveMpvOptionsForUrl(_stream.url), ...bufferOptions}
        : <String, String>{
            ...bufferOptions,
            // File-cache creation can fail for provider HTTP URLs on Windows,
            // and mpv still has the in-memory buffer configured above.
            'cache-on-disk': 'no',
            'demuxer-max-back-bytes': '48MiB',
            'network-timeout': '15',
          };
    // Logged unconditionally, including `normal`. Gating it on the options
    // being non-empty meant a diagnostics export could not tell "the user chose
    // normal" from "the preset never reached the player" — which is exactly the
    // question a buffering report asks.
    _logPlayback(
      'buffer preset=${_bufferPreset.storageName} '
      'mpv=${bufferOptions.isEmpty ? 'defaults' : bufferOptions}',
    );

    final videoOptions = nativeWindowHandle != null
        ? <String, String>{
            // On Windows, prefer mpv's D3D11 path and advertise HDR metadata
            // to the display stack. With a native HWND, mpv presents directly
            // instead of round-tripping frames through Flutter's SDR texture.
            'vid': 'auto',
            // gpu-next is libplacebo's renderer; it has the modern HDR and
            // Dolby Vision (P5/P8) handling the legacy 'gpu' VO lacks. Requires
            // a libplacebo-enabled libmpv (see windows/libmpv/README.md);
            // falls back to 'gpu' when that build isn't present.
            'vo': 'gpu-next,gpu',
            'gpu-api': 'd3d11',
            'gpu-context': 'd3d11',
            // Hardware-decode on the GPU. `auto-safe` lets mpv negotiate the
            // best working method and fall back cleanly to software when a
            // codec/driver combo isn't supported — forcing `d3d11va` could
            // half-init and stall/desync. 4K HEVC/10-bit is too heavy for
            // software decode, so we want HW.
            //
            // **Windows asks for `auto-copy`, not `auto-safe`.** `auto-safe`
            // negotiates d3d11va *zero-copy*, and that is the path that loses
            // the bottom band on 1080p HEVC: the decoder hands the presenter a
            // surface whose last rows are never written, so the chroma plane's
            // unwritten bytes show green along the bottom of the picture — the
            // "green stripe". `auto-copy` keeps the decoder on the GPU but
            // copies each frame back to system memory before presentation, the
            // copy the zero-copy path omits. The windowed VOD route now runs on
            // this native surface, so the band it used to fix on the embedded
            // route has to be fixed here too. Linux keeps `auto-safe` (vaapi/drm
            // zero-copy is the point there and the band was never reported).
            'hwdec': Platform.isWindows ? 'auto-copy' : 'auto-safe',
            // 10-bit swapchain so HDR/10-bit output isn't truncated to 8-bit,
            // without forcing the desktop into HDR globally.
            'd3d11-output-format': 'rgb10_a2',
            'osd-level': '1',
            'target-colorspace-hint': 'yes',
            'tone-mapping': 'auto',
            'hdr-compute-peak': 'yes',
            // Derived from the resolved initial mode, not hardcoded — these
            // must agree or the chip names a mode the picture isn't in. All
            // three levers, not just panscan: the index is restored from the
            // user's stored choice now, so it can open on 16:9 or 4:3, which
            // only `video-aspect-override` expresses.
            'panscan': kAspectModes[_aspectModeIndex].panscan,
            'keepaspect': kAspectModes[_aspectModeIndex].keepaspect,
            'video-aspect-override': kAspectModes[_aspectModeIndex].aspect,
            'sub-ass': 'yes',
            'sub-visibility': 'yes',
            'secondary-sub-visibility': 'yes',
            'sub-use-margins': 'no',
          }
        : embeddedVideoOptionsForPlatform();

    // The marker file / `IPTVS_HWDEC` env var is the app's only supported way
    // to A/B a decode or present path without shipping a build per arm. It was
    // wired into the preview controller only, which left the surface that
    // actually regressed (VOD on the embedded texture, after `0767d78` moved
    // it off the native HWND surface) with no way to bisect at all: no override
    // reached mpv and no override line reached the exportable log. Scoped to
    // the embedded path, matching its name and the native surface's "mpv owns
    // both ends" argument in hwdec_policy.dart.
    final overrideOptions = nativeWindowHandle == null
        ? embeddedMpvOverrides()
        : const <String, String>{};
    // Unconditional on the embedded path, including `none`: "did my change
    // take effect" has already cost this investigation several wrong turns, and
    // an absent line is indistinguishable from a build that never read it.
    if (nativeWindowHandle == null) {
      _logPlayback('mpv overrides: ${embeddedOverrideSummary()}');
    }

    final nativeWindowOptions = nativeWindowHandle == null
        ? const <String, String>{}
        : <String, String>{
            'wid': nativeWindowHandle.toString(),
            'force-window': 'yes',
            'keepaspect-window': 'yes',
          };

    // Settings → Proxy ("Streams: Live / Movies / Series"). mpv reads
    // `http-proxy` when it opens the URL, so it belongs with the other
    // load-time options; absent means direct, which is what every build did
    // before the switch existed.
    final streamProxy = await _resolveStreamProxy();
    if (streamProxy != null) {
      _logPlayback('stream proxy ${streamProxy.label} (${streamProxy.type})');
    }

    // Order matters: options apply sequentially, and `wid` must land before
    // `vo`/`force-window`. Setting `vo=gpu-next` on an already-playing player
    // (the preview hot-swap) with no `wid` yet makes mpv create the VO in its
    // *own* top-level window, then recreate it into the child surface when
    // `wid` arrives — visible as a stray window popping up during the
    // preview → fullscreen handoff.
    await applyMpvOptions(platform, {
      ...options,
      ...nativeWindowOptions,
      ...videoOptions,
      ...overrideOptions,
      if (streamProxy != null) 'http-proxy': mpvProxyOptionValue(streamProxy),
      // Last, so it can't be shadowed by the maps above and lands on the
      // player whatever the live/VOD split decided.
      ...kMpvLogFilter,
    }, onWarn: (message) => _logPlayback('warn $message'));
  }

  // Logs which video output / decoder mpv actually initialized — tells us
  // whether `gpu-next` loaded or fell back to `gpu`, and the active colorspace.
  Future<void> _logActiveVideoOutput() async {
    if (_loggedActiveVo && _loggedHwdec) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      if (!_loggedActiveVo) {
        final vo = await platform.getProperty('current-vo');
        if (vo.isNotEmpty) {
          _loggedActiveVo = true;
          _logPlayback('active vo=$vo');
        }
      }
      // The decoder initializes a beat after the VO, so hwdec-current is often
      // still empty on the first videoParams event — only log it (once) once it's
      // actually engaged, so an empty reading isn't mistaken for software decode.
      if (!_loggedHwdec) {
        final hwdec = await platform.getProperty('hwdec-current');
        if (hwdec.isNotEmpty && hwdec != 'no') {
          _loggedHwdec = true;
          _logPlayback('active hwdec=$hwdec');
        }
      }
    } catch (error) {
      _loggedActiveVo = true;
      _loggedHwdec = true;
      _logPlayback('warn query active vo failed: $error');
    }
  }

  Future<void> _setNativeHeaderOptions(
    NativePlayer platform,
    Map<String, String> headers,
  ) async {
    final userAgent = headers.entries
        .where((entry) => entry.key.toLowerCase() == 'user-agent')
        .map((entry) => entry.value)
        .firstOrNull;
    if (userAgent != null && userAgent.isNotEmpty) {
      try {
        await platform.setProperty('user-agent', userAgent);
      } catch (error) {
        _logPlayback('warn mpv user-agent failed: $error');
      }
    }
    final referrer = headers.entries
        .where((entry) {
          final key = entry.key.toLowerCase();
          return key == 'referer' || key == 'referrer';
        })
        .map((entry) => entry.value)
        .firstOrNull;
    if (referrer != null && referrer.isNotEmpty) {
      try {
        await platform.setProperty('referrer', referrer);
      } catch (error) {
        _logPlayback('warn mpv referrer failed: $error');
      }
    }
  }

  /// Persist the embedded or Linux-native player's current VOD position. The
  /// Android native Activity and the iOS presented controller report their
  /// position via `nativeClosed` instead.
  ///
  /// Returns the write's Future so exit paths can await it — the "Continue
  /// watching" rail is reloaded right after this route pops, and `pop()`'s
  /// Future resolves as soon as `pop()` is *called*, well before this route's
  /// `dispose()` (previously the only place a generic Back saved the final
  /// position) actually runs on the next frame. A fire-and-forget save there
  /// raced the reload and reliably lost, which is why the rail looked stale
  /// until a manual refresh re-read the by-then-completed write.
  ///
  /// [finish] marks the end of watching this title (route closing, stepping to
  /// a sibling, or reaching the end). Local saving and cloud syncing are
  /// deliberately separate rhythms — the position is written every 30 s of
  /// playback, while the cloud gets a debounced push — so the "done here" half
  /// has to be said out loud; without it a closed player would leave its last
  /// position queued for up to a launch.
  Future<void> _persistPlaybackPosition({
    bool completed = false,
    bool finish = false,
  }) async {
    final playback = widget.playback;
    if (playback == null || _isLive) return;
    // Android's Activity and iOS's presented controller both own the position
    // and report it back through `nativeClosed`; this `_player` is idle, so
    // reading its (zero) position here would overwrite the real one. Android
    // can still be *asked* (see [_persistNativeAndroidPosition]) — which is what
    // a VOD step needs, because the outgoing title never sees `nativeClosed`.
    if ((Platform.isAndroid || Platform.isIOS) && _nativePlaybackLaunched) {
      if (Platform.isAndroid) {
        await _persistNativeAndroidPosition(
          playback,
          finish: finish,
          completed: completed,
        );
      }
      return;
    }
    // A VOD step moves the route onto a sibling the launch context never named,
    // so the write has to follow the cursor — otherwise the episode that just
    // finished is saved under the title it replaced.
    final itemId = _currentVodItem?.id ?? playback.itemId;
    final kind = _currentVodItem?.kind ?? playback.kind;
    final linuxSession = _linuxNativeSession;
    if (linuxSession != null) {
      final linuxState = await linuxSession.playbackState();
      if (linuxState == null) return;
      _recordLearnedMediaDuration(linuxState.duration);
      await playback.db.savePlaybackPosition(
        playback.sourceId,
        kind,
        itemId,
        position: completed ? linuxState.duration : linuxState.position,
        duration: linuxState.duration,
        completed: completed,
      );
      if (finish) playback.db.requestWatchSync();
      return;
    }
    final position = completed
        ? _player.state.duration
        : _player.state.position;
    final duration = _player.state.duration;
    if (duration <= Duration.zero && !completed) return;
    _recordLearnedMediaDuration(duration > Duration.zero ? duration : position);
    await playback.db.savePlaybackPosition(
      playback.sourceId,
      kind,
      itemId,
      position: position,
      duration: duration > Duration.zero ? duration : position,
      completed: completed,
    );
    if (finish) playback.db.requestWatchSync();
  }

  /// The position an **Android** session is at, read from the Activity.
  ///
  /// The Activity owns playback there and reports its position only on exit
  /// (`nativeClosed`), so anything that swaps the stream *inside* the session —
  /// a VOD Previous/Next step — used to lose the outgoing title's resume point
  /// entirely ("the position is not remembered when I press Next"). This asks
  /// the Activity instead: its `uiState.positionMs` is the same value the
  /// scrubber draws, updated by the progress ticker.
  ///
  /// Silent about failure on purpose: a missing handler (older build) or an
  /// Activity that is already finishing means "nothing to save", not an error
  /// the user should see mid-step.
  Future<void> _persistNativeAndroidPosition(
    PlaybackContext playback, {
    bool finish = false,
    bool completed = false,
  }) async {
    Map<String, Object?>? map;
    try {
      map = await _nativeHdrPlayer.invokeMapMethod<String, Object?>(
        'playerPosition',
      );
    } on MissingPluginException {
      return;
    } catch (error) {
      _logPlayback('native position read failed: ${_redactPlayback('$error')}');
      return;
    }
    final positionMs = (map?['positionMs'] as num?)?.toInt() ?? 0;
    final durationMs = (map?['durationMs'] as num?)?.toInt() ?? 0;
    if (durationMs <= 0) return;
    // The cursor, not the launch item: a step has already moved it.
    final itemId = _currentVodItem?.id ?? playback.itemId;
    final kind = _currentVodItem?.kind ?? playback.kind;
    final duration = Duration(milliseconds: durationMs);
    _recordLearnedMediaDuration(duration);
    await playback.db.savePlaybackPosition(
      playback.sourceId,
      kind,
      itemId,
      position: completed ? duration : Duration(milliseconds: positionMs),
      duration: duration,
      completed: completed,
    );
    if (finish) playback.db.requestWatchSync();
  }

  /// One-shot write-back of a run-length actually discovered by playback, so
  /// the catalogue card shows it afterwards. A movie whose playlist row carried
  /// no `#EXTINF` duration starts life without one; the file itself is the
  /// only thing that knows. Movies only, once per route — repeated ticks and
  /// the native close relay both funnel here and must agree on one value.
  void _recordLearnedMediaDuration(Duration duration) {
    final playback = widget.playback;
    if (playback == null) return;
    final current = _currentVodItem;
    final kind = current?.kind ?? playback.kind;
    if (kind != ContentKind.movie) return;
    if (_mediaDurationRecorded || duration <= Duration.zero) return;
    _mediaDurationRecorded = true;
    unawaited(
      playback.db.updateLearnedMediaDuration(
        playback.sourceId,
        kind,
        current?.id ?? playback.itemId,
        duration,
      ),
    );
  }

  @override
  void dispose() {
    _logPlayback('player dispose instance=${identityHashCode(this)}');
    // The zap controller is the *caller's* (it outlives this route long enough
    // for the channel list to read where the session ended), so unhook rather
    // than dispose — and unhook the play/stop callbacks too, or a settle that
    // lands after the pop would reopen a torn-down surface.
    final zap = _zap;
    if (zap != null) {
      zap.removeListener(_onZapChanged);
      // The countdown's listener goes with it. It is *not* disposed here —
      // `AutoSwitch` belongs to the controller, which outlives this route and is
      // the caller's to dispose; dropping the subscription is the whole of what
      // this route owns, and a mode left running on a popped route is the
      // controller's business, not a leak this one can prevent.
      zap.autoSwitch.removeListener(_onAutoSwitchChanged);
      zap.onPlay = null;
      zap.onStopCurrent = null;
    }
    if (_lifecycleObserverRegistered) {
      WidgetsBinding.instance.removeObserver(this);
      _lifecycleObserverRegistered = false;
    }
    silenceRequest.removeListener(_onSilenceRequested);
    resumeRequest.removeListener(_onResumeRequested);
    final token = _hdrToken;
    if (token != null) {
      _hdrOwner.release(token);
    }
    // Balances every acquire this route made (the embedded branch of `_open`
    // and the `engineFailed` fallback), and is a no-op if it made none — an
    // AVPlayer-routed route never claims here, and the presented controller
    // released its own claim independently. Unbalanced, this would leave the
    // process-wide session active forever and block other apps from resuming
    // audio, which is why it sits with the other unconditional teardown.
    unawaited(_iosAudioSession.release());
    _positionPersistTimer?.cancel();
    // The route is going away, so a pending iOS fallback is moot — but the
    // poll must not outlive it (it captures `this` and calls setState).
    _iosFallbackPending = false;
    _iosFallbackTimer?.cancel();
    _iosFallbackTimer = null;
    // Last-resort safety net (e.g. dispose without an explicit exit path) —
    // the real save-before-pop is in _exitAndPop/nativeClosed, both of which
    // run and complete well before this.
    unawaited(
      _persistPlaybackPosition(
        completed: _player.state.completed,
        finish: true,
      ),
    );
    final reconnectTimer = _reconnectTimer;
    if (reconnectTimer != null) {
      final wasActive = reconnectTimer.isActive;
      reconnectTimer.cancel();
      if (wasActive) ResourceCounters.decReconnectTimers();
    }
    _zapBlackoutTimer?.cancel();
    _zapBlackoutTimer = null;
    _controlSyncThrottle?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _flushDedup();
    if (Platform.isWindows && _windowsNativeSurface != null) {
      _scheduleWindowsNativeTeardown();
    }
    unawaited(_teardownLinuxNative());
    _disposePlayerNonBlocking();
    super.dispose();
  }

  /// Tears down the Linux-native session state: marks closing, cancels the
  /// IPC subscriptions, and — only if this call is the one that still owns a
  /// live session (_exitAndPop, _finishLinuxNativePlayback, or dispose may
  /// each get here first) — disposes it and decrements its counter, so no
  /// path can double-decrement. Sole teardown implementation; `dispose()`
  /// fire-and-forgets it, `_exitAndPop` awaits it.
  Future<void> _teardownLinuxNative() async {
    _linuxNativeClosing = true;
    final controlSub = _linuxNativeControlSub;
    final playbackSub = _linuxNativePlaybackSub;
    _linuxNativeControlSub = null;
    _linuxNativePlaybackSub = null;
    final linuxSession = _linuxNativeSession;
    _linuxNativeSession = null;
    await controlSub?.cancel();
    await playbackSub?.cancel();
    if (linuxSession != null) {
      await linuxSession.dispose();
      ResourceCounters.decLinuxNativeSessions();
    }
  }

  void _disposePlayerNonBlocking() {
    if (!_ownsPlayer) return;
    final platform = _player.platform;
    if (Platform.isWindows && platform is NativePlayer) {
      unawaited(
        platform
            .dispose(synchronized: false)
            .then((_) => ResourceCounters.decMediaKitPlayers()),
      );
    } else {
      unawaited(
        _player.dispose().then((_) => ResourceCounters.decMediaKitPlayers()),
      );
    }
  }

  void _back() {
    unawaited(_exitAndPop());
  }

  /// The picture's long press (and a long OK with the chrome down): leave the
  /// player and let the channel list open the TV guide on **this** channel.
  ///
  /// The guide is a Flutter route and a television's player is a native
  /// Activity, so it cannot be drawn over the video: this is a handover, and
  /// the flag is how the list knows to open the guide instead of just returning
  /// to the channel rows. No-op off a zapping route (`onOpenGuide` is null
  /// there), so VOD never loses its long presses.
  Future<void> _requestGuide() async {
    // The guide is a list of channels: on VOD there is nothing to open.
    if (!_isLive) return;
    debugPrint(
      'iptvs-guide request native=$_nativePlaybackLaunched '
      'android=${Platform.isAndroid} channel=${_zap?.playing.channel.id}',
    );
    requestPlayerGuide(channelId: _zap?.playing.channel.id);
    if (Platform.isAndroid && _nativePlaybackLaunched) {
      // **The Activity owns the screen**, so it must go away before this route
      // pops: popping first leaves the player visible with no Dart behind its
      // buttons. The request above is already in hand, so the list opens the
      // guide once `nativeClosed` pops this route.
      try {
        await _nativeHdrPlayer.invokeMethod<void>('close');
        return;
      } on MissingPluginException {
        // Older native build without `close`: fall through to the Dart pop.
      } catch (_) {
        // The Activity is still up; popping would strand it. Leave playback be.
        return;
      }
    }
    await _exitAndPop();
  }

  Future<void> _exitAndPop() async {
    // Hand the window back before leaving. `defaultEnterNativeFullscreen` has
    // no owner but this route, so skipping it would strand the whole app
    // fullscreen after the player closed.
    await _setEmbeddedWindowFullscreen(false);
    // Await the final position write before popping — see the doc comment on
    // _persistPlaybackPosition for why this can't be fire-and-forget here.
    await _persistPlaybackPosition(
      completed: _player.state.completed,
      finish: true,
    );
    await _teardownLinuxNative();
    if (Platform.isWindows && _nativePlaybackLaunched) {
      await _prepareWindowsNativeExit();
      _scheduleWindowsNativeTeardown(prepared: true);
    }
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop(_didWindowsHotSwap);
    }
  }

  void _toggleFavorite() {
    if (!_canFavorite) return;
    final next = !_favorite;
    setState(() => _favorite = next);
    unawaited(_writeFavorite(next));
  }

  void _seekBy(int seconds) {
    if (_isLive) return; // live has no meaningful timeline to seek
    if (_linuxNativeSession != null) {
      unawaited(_linuxNativeSession!.command(['seek', seconds, 'relative']));
      return;
    }
    final pos = _player.state.position + Duration(seconds: seconds);
    _player.seek(pos < Duration.zero ? Duration.zero : pos);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _transparentHandoff ? Colors.transparent : Colors.black,
      body: CallbackShortcuts(
        bindings: {
          // Typed numbers are **not** bound here: the digits go to
          // `_handleZapInput` in the shared zap block below, so the controller
          // — which owns the entry and the quick-list mode — is their only
          // route. What this surface adds is the *chip* and the confirm keys.
          const SingleActivator(LogicalKeyboardKey.escape): () {
            // In the mini-player Escape restores the full player instead of
            // tearing the route down under a window that would stay tiny.
            if (_isNativeMiniPlayer) {
              unawaited(_toggleNativeMiniPlayer());
              return;
            }
            // Reconnecting pins the chrome (so the exit is visible); Escape
            // itself must leave in one press rather than peeling rungs that
            // the pin immediately re-raises.
            if (_reconnecting) {
              _back();
              return;
            }
            if (_handleZapInput(const ZapCommand(ZapCommandKind.back))) return;
            // Deliberately **no** `_handlePlaybackInput()` here, unlike every
            // other binding: Escape is the peel key, and revealing the chrome
            // first would make the "hide visible chrome" rung undo the reveal
            // instead of peeling — Escape from a hidden-chrome player would
            // then never reach the exit rung at all.
            //
            // Single-press peel on the shared embedded overlay (Linux + Windows
            // SDR): one rung per press — info panel, then visible chrome — and
            // only once nothing is left does the press exit, which is the
            // native overlays' menu→info→hide→exit ladder. (An open track/
            // subtitle/speed menu is a modal route that answers Escape itself,
            // so it peels first without this binding ever running.) The
            // on-screen back arrow still exits directly (handled inside the
            // overlay).
            if (_embeddedSurfaceKey.currentState?.handleBackPeel() ?? false) {
              return;
            }
            _back();
          },
          const SingleActivator(LogicalKeyboardKey.space): () {
            _handlePlaybackInput();
            unawaited(_togglePlayback());
          },
          const SingleActivator(LogicalKeyboardKey.select): () {
            // A half-typed channel number commits on OK rather than waiting
            // out its idle timer; only then does OK mean what it always did.
            if (_handleZapInput(const ZapCommand(ZapCommandKind.activate))) {
              return;
            }
            _handlePlaybackInput();
            // While a number is being typed, OK confirms it — it is "take this
            // channel", not "toggle the channel already playing".
            if (_commitNumberIfActive()) return;
            unawaited(_togglePlayback());
          },
          const SingleActivator(LogicalKeyboardKey.enter): () {
            // A half-typed channel number commits on OK rather than waiting
            // out its idle timer; only then does OK mean what it always did.
            if (_handleZapInput(const ZapCommand(ZapCommandKind.activate))) {
              return;
            }
            _handlePlaybackInput();
            if (_commitNumberIfActive()) return;
            unawaited(_togglePlayback());
          },
          // A keypad's Enter was unbound before number entry existed, so it only
          // gains the confirm — no playback side effect is invented for it.
          const SingleActivator(LogicalKeyboardKey.numpadEnter): () {
            _handlePlaybackInput();
            _commitNumberIfActive();
          },
          const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () {
            _handlePlaybackInput();
            unawaited(_togglePlayback());
          },
          const SingleActivator(LogicalKeyboardKey.mediaPlay): () {
            _handlePlaybackInput();
            _player.play();
          },
          const SingleActivator(LogicalKeyboardKey.mediaPause): () {
            _handlePlaybackInput();
            _player.pause();
          },
          // Live + chrome hidden: Left opens the quick list (Phase 6 — not
          // consumed yet, so it falls through and simply reveals the chrome)
          // and Right is the "last channel" toggle. Both are free on live
          // today: `_seekBy` early-returns for a live stream, so these were
          // dead keys there.
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
            // Left opens the quick list, and once it is open Left is how the
            // mode stack is climbed back up (schedule → channels →
            // categories → closed) — the same peel-one-rung shape the live
            // tab's Back ladder uses, and the mirror of Right descending it.
            if (_zapArrowKeysActive &&
                _handleZapInput(
                  ZapCommand(
                    _zapListOpen
                        ? ZapCommandKind.back
                        : ZapCommandKind.openList,
                  ),
                )) {
              return;
            }
            _handlePlaybackInput();
            _seekBy(-seekStepSeconds.value);
          },
          const SingleActivator(LogicalKeyboardKey.arrowRight): () {
            if (_zapArrowKeysActive &&
                _handleZapInput(
                  ZapCommand(
                    _zapListOpen
                        ? ZapCommandKind.descend
                        : ZapCommandKind.previousChannel,
                  ),
                )) {
              return;
            }
            _handlePlaybackInput();
            _seekBy(seekStepSeconds.value);
          },
          const SingleActivator(LogicalKeyboardKey.keyF): () {
            _handlePlaybackInput();
            // Gate on the *surface*, not the platform. This used to read
            // `Platform.isLinux`, which sent the Windows **SDR-embedded** path
            // — the common Windows live path, reached through the same-channel
            // preview→fullscreen handoff — into `_toggleNativeFullscreen()`,
            // where it early-returned on `!_usesWindowsNativeSurface` and did
            // nothing at all, while the on-screen button sat there tooltipped
            // "Fullscreen (F)" and worked.
            unawaited(_toggleFullscreenForCurrentSurface());
          },
          // `M`: mini-player on the Windows native surface (the native side
          // owns the window geometry, so it can only act there), mute
          // everywhere else — which is what the Linux Lua OSD has always bound
          // it to, and the usual media-player convention. The two surfaces are
          // mutually exclusive, so there is no real collision.
          const SingleActivator(LogicalKeyboardKey.keyM): () {
            _handlePlaybackInput();
            if (_usesWindowsNativeSurface) {
              _toggleNativeMiniPlayer();
              return;
            }
            _embeddedSurfaceKey.currentState?.toggleMute();
          },
          // `P`: picture-in-picture on every Windows surface. `M` stays mute
          // on the embedded one, where it always meant that; the native
          // surface also answers P in the runner's key ring.
          const SingleActivator(LogicalKeyboardKey.keyP): () {
            _handlePlaybackInput();
            if (Platform.isWindows) {
              unawaited(_toggleNativeMiniPlayer());
            }
          },
          // Ctrl+R: random zapping — a zap picks a random channel instead of
          // the next one. Toggled in-session and persisted through the
          // controller's `onRandomChanged`; the acknowledgement is the banner's
          // transient message.
          const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
            _zap?.toggleRandom();
          },
          if (_usesSharedEmbeddedOverlay) ...{
            const SingleActivator(LogicalKeyboardKey.keyI): () {
              _handlePlaybackInput();
              _embeddedSurfaceKey.currentState?.toggleInfo();
            },
            const SingleActivator(LogicalKeyboardKey.keyS): () {
              _handlePlaybackInput();
              _embeddedSurfaceKey.currentState?.toggleOverlayFavorite();
            },
            // Up/Down zap channels on a live stream **only while the chrome
            // is hidden**; with the bars on screen they stay volume, so the
            // control is never lost — just contextual, the same way the
            // native overlays hand the arrows to their control rows.
            const SingleActivator(LogicalKeyboardKey.arrowUp): () {
              // Over an open quick list the arrows move the **cursor**, and
              // they move it the way it looks: Up is one row up the list
              // (`zap:move:-1`), not "channel up", which is the next row
              // *down*. The dedicated page keys reach the list through the
              // ordinary commands instead, so Page Down walks the cursor down
              // — see the `pageDown` binding below and
              // `_handleQuickListCommand`.
              if (_zapArrowKeysActive &&
                  _handleZapInput(
                    _zapListOpen
                        ? const ZapCommand(ZapCommandKind.move, -1)
                        : const ZapCommand(ZapCommandKind.channelUp),
                  )) {
                return;
              }
              _handlePlaybackInput();
              _embeddedSurfaceKey.currentState?.adjustVolume(5);
            },
            const SingleActivator(LogicalKeyboardKey.arrowDown): () {
              if (_zapArrowKeysActive &&
                  _handleZapInput(
                    _zapListOpen
                        ? const ZapCommand(ZapCommandKind.move, 1)
                        : const ZapCommand(ZapCommandKind.channelDown),
                  )) {
                return;
              }
              _handlePlaybackInput();
              _embeddedSurfaceKey.currentState?.adjustVolume(-5);
            },
          },
          // Unambiguous zap keys: a dedicated remote key or a typed number
          // means one thing whether the chrome is up or not.
          if (_zapDirectKeysActive) ...{
            const SingleActivator(LogicalKeyboardKey.channelUp): () =>
                _handleZapInput(const ZapCommand(ZapCommandKind.channelUp)),
            const SingleActivator(LogicalKeyboardKey.channelDown): () =>
                _handleZapInput(const ZapCommand(ZapCommandKind.channelDown)),
            // The page keys run **against** the channel keys, and deliberately:
            // Page Down is "step forward" to a remote, the same gesture as a
            // scrollbar, so it advances the zap cursor while Page Up steps
            // back. The two families answer the same question from opposite
            // ends of the remote, and only the page pair is a stand-in for
            // CHANNEL_UP/DOWN on a keyboard, where "up" has no channel
            // meaning to preserve. What the *command* means is untouched —
            // `channelUp` is still the next channel.
            //
            // With the quick list open they page it, by a screenful rather than
            // by a row: they used to ride the same `channelUp`/`channelDown`
            // the arrows' one-row siblings resolve through, which made a page
            // key indistinguishable from an arrow.
            // The pair's handlers, not the raw commands, so the key and the transport
            // button cannot disagree - the VOD branch lives in one place.
            const SingleActivator(LogicalKeyboardKey.pageDown): () =>
                _zapListOpen
                ? _handleZapInput(
                    const ZapCommand(ZapCommandKind.move, kZapPageRows),
                  )
                : _stepNextEntry(),
            const SingleActivator(LogicalKeyboardKey.pageUp): () => _zapListOpen
                ? _handleZapInput(
                    const ZapCommand(ZapCommandKind.move, -kZapPageRows),
                  )
                : _stepPreviousEntry(),
            const SingleActivator(LogicalKeyboardKey.mediaLast): () =>
                _handleZapInput(
                  const ZapCommand(ZapCommandKind.previousChannel),
                ),
            // GUIDE is a dedicated key with no other meaning on this screen,
            // so — unlike Left — it opens the quick list whether the chrome
            // is up or not. Pressed again it closes it, because a dedicated
            // key that does nothing the second time reads as a dead remote.
            const SingleActivator(LogicalKeyboardKey.guide): _toggleQuickList,
            // `G` is the desktop stand-in for `GUIDE`, which no PC keyboard
            // has: the Windows native key ring already binds it and the Lua
            // OSD binds `g`, so without it the one desktop surface a Windows
            // SDR live stream actually lands on (this overlay) had no guide
            // key at all. Same toggle, same chrome-independence. It collides
            // with nothing — this screen binds only F, M, I and S.
            const SingleActivator(LogicalKeyboardKey.keyG): _toggleQuickList,
            // `Ctrl+Z` — the auto-switch mode's only key, on every surface that
            // has a keyboard.
            //
            // **Ctrl, not a bare `Z`:** this screen already binds `Z` in spirit
            // via the digit path's neighbours and, more to the point, a bare
            // letter on a screen with `F`/`M`/`I`/`S`/`G` reads as an
            // application shortcut the user has to discover; `Ctrl+Z` is the
            // one chord every desktop already has a muscle memory *and* the one
            // that is free on every remote and TV keyboard, where Ctrl is never
            // pressed for anything else. It is deliberately *not* the platform
            // undo chord, which this screen has no undo stack for.
            SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
                _handleZapInput(const ZapCommand(ZapCommandKind.autoSwitch)),
            for (final entry in kDigitEntryKeys.entries)
              SingleActivator(entry.key): () => _handleZapInput(
                ZapCommand(ZapCommandKind.digit, entry.value),
              ),
          },
        },
        child: Listener(
          onPointerHover: (_) => _handlePlaybackInput(),
          onPointerDown: (_) => _handlePlaybackInput(),
          onPointerMove: (_) => _handlePlaybackInput(),
          child: Focus(
            autofocus: true,
            child: Stack(
              children: [
                Positioned.fill(child: _playbackSurface()),
                // Zap mask: hides the previous channel's last frame, which
                // otherwise lingers in the embedded texture through the reopen.
                if (_zapBlackout)
                  const Positioned.fill(child: ColoredBox(color: Colors.black)),
                if (_error case final error?)
                  Positioned.fill(
                    child: PlayerErrorOverlay(
                      message: error,
                      onBack: _back,
                      // A surfaced iOS fallback must retry *the fallback*, not
                      // `_open`: `_open` would reuse the route's current stream,
                      // whose single-use Stalker `play_token` the failed AVPlayer
                      // attempt already burned. `_runIosFallbackNow` re-resolves
                      // through `_freshLiveStream` and keeps the VOD resume
                      // position. The tap itself is the visibility proof the
                      // deferral was waiting for.
                      onRetry: _iosFallbackPending ? _runIosFallbackNow : _open,
                      // Live has no "watched" notion and no sibling to step to,
                      // so the Ignore button is absent there.
                      onIgnore: (widget.playback != null && !_isLive)
                          ? () => unawaited(_ignoreCurrentTitle())
                          : null,
                    ),
                  ),
                // Windows draws its own "Reconnecting…" in the native overlay;
                // this covers the embedded media_kit path.
                if (_reconnecting && !_usesWindowsNativeSurface)
                  Positioned(
                    top: 24,
                    left: 0,
                    right: 0,
                    child: const Center(child: PlayerReconnectChip()),
                  ),
                // The number-entry chip, topmost so it reads over the overlay and
                // over the native surface's own controls. The same widget the
                // live list draws — a surface that grew its own copy is how the
                // two would stop agreeing.
                _numberEntryChip(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The native player (Android Activity / Windows HWND) renders over this route
  // and owns its own controls; this surface is only ever visible for the launch
  // flicker and is auto-popped on `nativeClosed`. Keep it a bare black fill — no
  // labels or buttons that would read as a stray extra screen.
  Widget _nativePlaybackOverlay() => const ColoredBox(color: Colors.black);

  // Redaction lives in net.dart (redactText) so the preview controller and
  // any other user-visible error path share the same scrubbing.
  String _redactPlayback(String value) => redactText(value);

  void _logPlayback(String message) {
    DiagnosticsLog.instance.add('player', message);
    developer.log(message, name: 'iptvs.player');
    debugPrint('[iptvs.player] $message');
  }

  // Collapses runs of identical messages (e.g. the hundreds of repeated
  // `hevc: Could not find ref with POC …` errors from bad DV P5 muxing) into a
  // single line plus a `(×N)` summary, so the exportable diagnostics stay
  // readable. Non-repeating lines pass straight through.
  String? _lastDedupMessage;
  int _dedupCount = 0;

  void _logPlaybackDeduped(String message) {
    if (message == _lastDedupMessage) {
      _dedupCount++;
      return;
    }
    _flushDedup();
    _lastDedupMessage = message;
    _logPlayback(message);
  }

  void _flushDedup() {
    if (_dedupCount > 0 && _lastDedupMessage != null) {
      _logPlayback('$_lastDedupMessage (×${_dedupCount + 1})');
    }
    _lastDedupMessage = null;
    _dedupCount = 0;
  }

  String _trackSummary(dynamic track) {
    final codec = track.codec == null ? '' : ' codec=${track.codec}';
    final decoder = track.decoder == null ? '' : ' decoder=${track.decoder}';
    final channels = track.channels == null
        ? ''
        : ' channels=${track.channels}';
    final rate = track.samplerate == null ? '' : ' rate=${track.samplerate}';
    final size = track.w == null || track.h == null
        ? ''
        : ' ${track.w}x${track.h}';
    return '${track.id}$codec$decoder$channels$rate$size';
  }

  /// Auto-advance at the end of a film or episode (VOD/series only).
  ///
  /// Triggered by a clean `completed` on the route's **own** engine, so it runs
  /// on the surfaces where this `_player` really is the stream: embedded, the
  /// Windows native HWND, and Linux's embedded fallback. A *separate* native
  /// engine — Android's Activity, iOS's presented controller — reports its own
  /// completion and never reaches here, exactly the way the transport's
  /// Previous/Next pair is not wired there either.
  ///
  /// The finished title is persisted **first**, so its full bar and the Continue
  /// watching rail are already correct even when nothing follows it or the next
  /// resolve fails.
  Future<void> _handleVodCompletion({bool fromNative = false}) async {
    if (!mounted || _isLive || _advancingVod || _steppingVod) return;
    // A separate native engine owns the stream and reports its completion by
    // its own route (`vodEnded`); a plain `completed` on this idle player would
    // describe nothing. The native event passes `fromNative`, which is the one
    // case where the advance is still this route's job.
    if (_separateEngineOwnsPlayback && !fromNative) return;
    final playback = widget.playback;
    if (playback == null) return;
    await _persistPlaybackPosition(completed: true, finish: true);
    final session = _vodStep;
    if (!playback.autoPlayNext || session == null) return;
    // The route's cursor, not the session's launch index: a manual step has
    // already moved it, and the item that just ended is the one it points at.
    final start = _vodIndex ?? session.index;
    _advancingVod = true;
    // Also take the *step* guard, not just the advance one: the resolve below
    // must not overlap a manual Previous/Next (two `resolveMedia` calls race on
    // the single provider connection exactly as two steps would).
    _steppingVod = true;
    try {
      final watched = await playback.db.readWatchedIds(
        playback.sourceId,
        playback.kind,
      );
      // An ignored title counts as done for advancing: the user said "don't
      // offer this again", not "play it forever".
      final ignored = await playback.db.readIgnoredIds(
        playback.sourceId,
        playback.kind,
      );
      for (var index = start + 1; index < session.items.length; index++) {
        final candidate = session.items[index];
        final resume = await playback.db.readPlaybackPosition(
          playback.sourceId,
          playback.kind,
          candidate.id,
        );
        final action = nextVideoActionFor(
          behavior: playback.nextBehavior,
          fullyWatched:
              watched.contains(candidate.id) || ignored.contains(candidate.id),
          hasResume: resume != null,
        );
        // A skipped sibling is not the answer — keep looking. The end of the
        // list is the only place this stops, and stopping is not an error: the
        // last title simply played out.
        if (action == NextVideoAction.skip) continue;
        StreamInfo? stream;
        try {
          stream = await session.resolve(candidate);
        } catch (error) {
          _logPlayback(
            'warn vod auto-advance resolve failed id=${candidate.id} '
            'detail=${_redactPlayback(error.toString())}',
          );
        }
        if (!mounted) return;
        if (stream == null) {
          // Resolve-first, commit-later, like the manual step: a failure here
          // leaves the cursor on the title that just ended rather than
          // announcing one that never opened.
          return;
        }
        _vodIndex = index;
        _vodTitle = candidate.title;
        _logPlayback('vod auto-advance to id=${candidate.id} (${action.name})');
        await _reopenOnCurrentSurface(
          stream,
          candidate.title,
          resume: action == NextVideoAction.resume ? resume!.position : null,
          duration: action == NextVideoAction.resume ? resume!.duration : null,
        );
        return;
      }
    } finally {
      _advancingVod = false;
      _steppingVod = false;
    }
  }
}
