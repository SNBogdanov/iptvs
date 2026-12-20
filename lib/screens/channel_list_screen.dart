import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyUpEvent, LogicalKeyboardKey, SystemNavigator;
import 'package:media_kit/media_kit.dart';

import '../data/app_database.dart';
import '../data/app_settings_store.dart';
import '../data/category_visibility.dart';
import '../data/device_class.dart';
import '../data/diagnostics_log.dart';
import '../data/last_channel_store.dart';
import '../data/library_repository.dart';
import '../data/net.dart';
import '../data/source_refresh_store.dart';
import '../data/source_store.dart';
import '../data/vod_card_orientation.dart';
import '../l10n/app_localizations.dart';
import '../sources/refresh_interval.dart';
import '../sources/source.dart';
import '../sources/source_config.dart';
import '../theme.dart';
import '../widgets/app_bar_action.dart';
import '../widgets/channel_number_chip.dart';
import '../widgets/profile_avatar.dart';
import '../widgets/routed_focus_node.dart';
import '../player/channel_number_entry.dart';
import '../player/next_video_policy.dart';
import '../player/ios_engine.dart';
import '../player/linux_native_session.dart';
import '../player/aspect_mode.dart' show aspectModeIndexOf;
import '../player/buffer_preset.dart';
import '../player/player_chrome_prefs.dart';
import '../player/player_guide_request.dart';
import '../player/play_open_timeout.dart';
import '../player/channel_dwell.dart';
import '../player/live_zap_controller.dart';
import '../player/zap_quick_list.dart';
import '../player/player_screen.dart';
import '../player/vod_step_session.dart';
import '../player/tray.dart'
    show
        alwaysOnTopEnabled,
        applyAlwaysOnTop,
        exitApp,
        resumeRequest,
        silenceRequest;
import 'channel_list_chrome.dart';
import 'diagnostics_screen.dart';
import 'epg_grid_screen.dart';
import 'favorites_controller.dart';
import 'favorites_order.dart';
import 'global_favorites_controller.dart';
import 'legal_screen.dart';
import 'live_controller.dart';
import 'live_focus_coordinator.dart';
import 'live_preview_controller.dart';
import 'live_row_layout.dart';
import 'live_tab_view.dart';
import 'media_category_cache.dart';
import 'media_paging.dart';
import 'media_sort.dart';
import 'media_tab_controller.dart';
import 'media_tab_view.dart';
import 'media_watch_filter.dart';

/// The ways [_ChannelListScreenState._openLivePlayer] can reconcile a running
/// live preview with a fullscreen open, decided purely from state so the
/// branching is unit-testable without a widget tree or a real platform.
/// Pinned by `test/fullscreen_handoff_test.dart`.
///
/// - [adoptNative]: Android's fullscreen Activity adopts the running shared
///   ExoPlayer engine (`SharedEngine`) — seamless, preview left playing.
/// - [adoptEmbedded]: the fullscreen [PlayerScreen] adopts the preview's
///   media_kit engine directly and keeps it playing through the handoff —
///   seamless on every non-Android platform, including Linux for **SDR streams
///   and all of X11** (the native mpv window buys nothing there). The one
///   exception is a **Wayland HDR** source (see [stopResolveFresh]).
/// - [stopResolveFresh]: a same-channel handoff where the fullscreen player is
///   about to run on a **different engine than the preview**, so there is
///   nothing to adopt. Two cases reach it:
///   * **Linux Wayland HDR** — the native mpv *process* takes over
///     (`linuxNativeLikely` is Wayland-gated and `streamLikelyHdr` is true),
///     the one case where the native window earns its cost (real HDR
///     passthrough). SDR/X11 stay [adoptEmbedded].
///   * **iOS AVPlayer** (`crossEngineFullscreen`) — the preview always runs on
///     embedded media_kit/libmpv, but an AVPlayer-routed channel goes
///     fullscreen on a presented `AVPlayerLayer` controller. AVPlayer cannot
///     adopt an mpv session.
///   Either way the preview must be *stopped* outright — pausing it would
///   leave its provider connection open (a single-connection portal then sees
///   two), and the preview's already-resolved stream carries a spent
///   single-use Stalker `play_token` — so the channel is re-resolved fresh too.
/// - [pausePreview]: a same-channel handoff that isn't adopted and doesn't
///   need [stopResolveFresh]'s connection teardown (chiefly Android falling
///   back to its embedded media_kit preview) — paused and resumed on return.
/// - [stopPreview]: a different-channel preview (last-channel zap,
///   EPG-grid play) — stopped outright so it neither doubles audio nor a
///   provider connection; not restarted on return.
/// - [none]: no preview is running that needs reconciling.
enum FullscreenHandoff {
  adoptNative,
  adoptEmbedded,
  stopResolveFresh,
  pausePreview,
  stopPreview,
  none,
}

/// Pure decision function behind [FullscreenHandoff] — see there for what
/// each outcome means and why. [linuxNativeLikely] is the Wayland-gated
/// native-worth-using predicate ([LinuxNativeSession.nativeLikelyAvailable];
/// already false off Linux and on X11). [streamLikelyHdr] is true when the
/// preview is rendering a PQ/HLG/Dolby-Vision source — the only case where the
/// native mpv window earns its non-seamless fresh-resolve cost. Together they
/// select [FullscreenHandoff.stopResolveFresh] *only* for Wayland+HDR; every
/// other Linux same-channel handoff (SDR, or X11) stays the seamless
/// [FullscreenHandoff.adoptEmbedded]. (A source that starts SDR then turns out
/// HDR still escalates later, inside `PlayerScreen._maybeEscalateLinuxNative`.)
///
/// [crossEngineFullscreen] is the iOS analogue of that pair, collapsed into one
/// flag because the caller already knows the answer with no probe: the preview
/// runs on embedded media_kit/libmpv, and `selectIosEngine` says this channel
/// goes fullscreen on **AVPlayer**. AVPlayer cannot adopt an mpv session, and a
/// merely *paused* media_kit engine still holds its provider connection —
/// provider accounts are single-connection, so two live engines break playback.
/// Hence the same stop-and-re-resolve treatment Wayland HDR gets. Defaults
/// false, so every non-iOS caller and every existing case is unaffected.
FullscreenHandoff decideFullscreenHandoff({
  required bool reusePreview,
  required bool sameChannelPreview,
  required bool previewHasStream,
  required bool isAndroid,
  required bool nativePreviewActive,
  required bool linuxNativeLikely,
  required bool previewPlaying,
  bool streamLikelyHdr = false,
  bool crossEngineFullscreen = false,
}) {
  final adoptPreview = reusePreview && sameChannelPreview && previewHasStream;
  if (adoptPreview && isAndroid && nativePreviewActive) {
    return FullscreenHandoff.adoptNative;
  }
  if (adoptPreview &&
      !isAndroid &&
      (crossEngineFullscreen || (linuxNativeLikely && streamLikelyHdr))) {
    return FullscreenHandoff.stopResolveFresh;
  }
  if (adoptPreview && !isAndroid) {
    return FullscreenHandoff.adoptEmbedded;
  }
  if (!previewPlaying) return FullscreenHandoff.none;
  if (sameChannelPreview) return FullscreenHandoff.pausePreview;
  return FullscreenHandoff.stopPreview;
}

/// Pure zap cursor: the index [direction] (+1 next / -1 previous) steps to from
/// the channel whose id is [currentId] in [channels], wrapping at both ends.
/// A missing current id starts from the ends (next → 0, previous → last), so
/// the first PgDn/PgUp in a session is never a silent no-op. Returns -1 when
/// there is nothing to zap to: an empty list, or a single-channel list whose
/// only channel *is* the current one. Classic `%` wrap is exact here because
/// the source's own id can occur once at most, and the caller filters the list
/// down to a single category/query/cross-source view before calling.
/// Pinned by `test/live_zap_test.dart`.
int liveZapIndex(List<Channel> channels, String? currentId, int direction) {
  if (channels.isEmpty) return -1;
  if (channels.length == 1 &&
      currentId != null &&
      channels.first.id == currentId) {
    return -1;
  }
  if (currentId == null) return direction > 0 ? 0 : channels.length - 1;
  final current = channels.indexWhere((c) => c.id == currentId);
  if (current < 0) return direction > 0 ? 0 : channels.length - 1;
  if (channels.length == 1) return -1;
  return (current + direction + channels.length) % channels.length;
}

/// What an OK/click on a channel row does on a wide (split-pane) layout, given
/// the preview's state for that same channel. Pure so the branching is
/// unit-testable; pinned by `test/fullscreen_handoff_test.dart`.
///
/// The [awaitPreviewThenOpen] rung is the one that used to be missing, and it
/// is the whole point of this function. A second OK landing while the preview's
/// own `create_link` was still in flight fell through to "start a preview" and
/// **restarted the channel**: a new resolve superseding the in-flight one (both
/// burning single-use Stalker `play_token`s) and, on Android,
/// `SharedEngine.openPreview` → `ExoPlayerEngine.load()` on the running engine —
/// a visible stream reload, after which the user still had to press OK a third
/// time to actually go fullscreen. It is an Android-TV-shaped bug: there the
/// preview is deliberate (OK starts it, see `_deliberatePreview`) and a remote
/// invites a second press while a slow portal resolves, whereas a phone bypasses
/// the preview entirely on its narrow layout and a desktop preview auto-starts
/// on hover well before the click.
enum ChannelPlayAction {
  /// This channel is previewing and resolved — go fullscreen, adopting it.
  openFullscreen,

  /// This channel's preview is still resolving. Wait for *that* resolve and
  /// then go fullscreen; never start a second one.
  awaitPreviewThenOpen,

  /// Nothing is previewing this channel (or its preview failed) — start one.
  startPreview,
}

/// Whether the live list draws EPG lines inside its rows.
///
/// **The one input the row extent and the row contents must agree on.** The
/// extent drives the selection model's `index * extent` scroll maths and is
/// handed to `LiveTabView` as its `itemExtent`, while `LiveTabView` re-derives
/// the row layout from the same metrics — so a view that answers this
/// differently on the two sides scrolls by a height its rows aren't drawn at.
///
/// The two views are asked **different questions**, which is the whole point of
/// this being one function rather than a bare `hasEpg` read. [hasEpg] is
/// whether the *active* source has a guide; [hasCrossSourceEpg] is whether the
/// cross-source Favorites view has one of its own. Reading `hasEpg` in the
/// cross-source view laid its rows out at 68.1 px inside an itemExtent of
/// 105.9 — the active source having a guide says nothing about whether a
/// foreign row will draw one.
///
/// The cross-source view's guide is keyed by `(sourceId, channelId)` and
/// reaches the rows through `LiveTabView.epgFor`; it is deliberately *not* the
/// active source's maps, which are keyed by channel id alone and would print
/// another provider's programme against a foreign row.
///
/// Pure and top-level for the same reason as
/// [shouldLeaveCrossSourceFavoritesView]: the screen that uses it can only be
/// widget-tested with libmpv present, which no Windows dev box has.
/// [expectsEpg] is the active source saying a guide is on its way before one
/// has arrived — see `LiveController.expectsEpg`. It applies only to the
/// ordinary views: the cross-source Favorites view is fed by a different
/// controller with its own guide, and the active source's expectations say
/// nothing about whether a *foreign* row will draw one.
bool liveRowsShowEpg({
  required String? categoryId,
  required bool hasEpg,
  required bool hasCrossSourceEpg,
  required bool expectsEpg,
}) => categoryId == kAllSourcesFavoritesCategoryId
    ? hasCrossSourceEpg
    : hasEpg || expectsEpg;

/// Prefix of the id a **union** live filter travels under (`_liveFilterIds`),
/// e.g. in the player's zap range and in the quick list's categories mode. The
/// same encoding is persisted for a >=2 selection, so a restored union and a
/// live one are indistinguishable to everything downstream.
const String kMultiLiveCategoryPrefix = 'multi:';

/// Separator inside [kMultiLiveCategoryPrefix]'s ids — NUL, which no provider
/// category id contains.
const String kLiveCategorySeparator = '\u0000';

/// Canonical id for the union of [ids]: sorted, so two equal selections are the
/// same id however they were built.
String multiLiveCategoryId(Iterable<String> ids) =>
    '$kMultiLiveCategoryPrefix'
    '${(ids.toList()..sort()).join(kLiveCategorySeparator)}';

/// The category ids inside [multiLiveCategoryId]'s output.
List<String> multiLiveCategoryIds(String id) => id
    .substring(kMultiLiveCategoryPrefix.length)
    .split(kLiveCategorySeparator)
    .where((categoryId) => categoryId.isNotEmpty)
    .toList(growable: false);

/// Whether the live tab must fall back to "All" because the cross-source
/// Favorites view is selected but no longer offered.
///
/// Its category entry only appears while a favorite exists in a source other
/// than the active one, so unfavoriting the last foreign favorite — or
/// switching to a source where every remaining favorite is local — removes the
/// entry from the pane while the selection still points at it, leaving an empty
/// list selected on a category the user can neither see nor move off. The
/// per-source Favorites view has always had this fallback; this is the same
/// rule for the cross-source one.
bool shouldLeaveCrossSourceFavoritesView({
  required String? categoryId,
  required bool hasForeignFavorites,
}) => categoryId == kAllSourcesFavoritesCategoryId && !hasForeignFavorites;

ChannelPlayAction decideChannelPlayAction({
  required bool sameChannelPreview,
  required bool previewHasStream,
  required bool previewLoading,
}) {
  if (!sameChannelPreview) return ChannelPlayAction.startPreview;
  if (previewHasStream) return ChannelPlayAction.openFullscreen;
  if (previewLoading) return ChannelPlayAction.awaitPreviewThenOpen;
  // Same channel, not loading, no stream: the preview errored out. Retrying it
  // is the useful answer, and it's what a first OK would have done.
  return ChannelPlayAction.startPreview;
}

/// Native Linux discovery may spawn/version-check an external mpv process on
/// its first call. Pay that cost only when its result can change the handoff:
/// a same-channel HDR preview that would otherwise be adopted embedded.
/// Non-preview opens and SDR previews go straight through; if an initially SDR
/// stream later reports HDR, [PlayerScreen] still performs its one-shot
/// embedded-to-native escalation.
bool shouldProbeLinuxNativeForHandoff({
  required bool isLinux,
  required bool reusePreview,
  required bool sameChannelPreview,
  required bool previewHasStream,
  required bool streamLikelyHdr,
}) =>
    isLinux &&
    reusePreview &&
    sameChannelPreview &&
    previewHasStream &&
    streamLikelyHdr;

/// Every downstream boolean [_ChannelListScreenState._openLivePlayer] needs
/// from a [FullscreenHandoff], derived here instead of re-tested against the
/// raw inputs at the call site — a duplicate formula there previously could
/// (and once did) desync from the actual decision when preview state changed
/// across an `await`. Pinned by `test/fullscreen_handoff_test.dart`.
extension FullscreenHandoffDerived on FullscreenHandoff {
  /// The fullscreen player adopts a still-running preview engine — Android's
  /// shared native engine or the embedded media_kit one — and the preview
  /// keeps playing straight through the handoff.
  bool get seamless =>
      this == FullscreenHandoff.adoptNative ||
      this == FullscreenHandoff.adoptEmbedded;

  /// [PlayerScreen] should adopt the preview's embedded media_kit
  /// [Player]/`VideoController` directly. Never true on Android — that's
  /// [adoptsNativePreview] instead.
  bool get adoptsEmbeddedPreview => this == FullscreenHandoff.adoptEmbedded;

  /// Android's fullscreen Activity should adopt the running shared native
  /// preview engine.
  bool get adoptsNativePreview => this == FullscreenHandoff.adoptNative;

  /// Linux native mpv is about to take over: the preview must be stopped and
  /// the channel re-resolved fresh (a spent play_token) rather than adopted.
  bool get stopsAndResolvesFresh => this == FullscreenHandoff.stopResolveFresh;

  /// A same-channel, non-adopted handoff: pause the preview and resume it on
  /// return.
  bool get pausesPreview => this == FullscreenHandoff.pausePreview;

  /// A different-channel preview: stop it outright, not restarted on return.
  bool get stopsPreview => this == FullscreenHandoff.stopPreview;
}

/// What [_ChannelListScreenState._openLivePlayer] does with the live preview
/// once the fullscreen route has popped.
enum PreviewReturnAction {
  /// The player hot-swapped this player's video output onto the Windows native
  /// HDR surface, which has just been torn down — the engine can't be reused
  /// for the preview's texture.
  discardPlayer,

  /// Stop it outright and drop the selection.
  stop,

  /// Restart the *same* channel (the cross-engine stop-and-resolve-fresh case,
  /// where the preview was only stopped to free the connection).
  restartSameChannel,

  /// Resume an adopted engine that never stopped, restoring its mute.
  resumeAdopted,

  /// Resume a same-channel preview that was merely paused.
  resumePaused,

  /// The session zapped away from the launch channel: stop the preview (which
  /// is either the launch channel or an adopted engine in an unknown state)
  /// and start it fresh on the channel the session **ended** on.
  restartOnEndedChannel,

  /// Nothing to reconcile.
  none,
}

/// Pure counterpart of the return leg's branch chain, so the one rule that is
/// easy to get wrong can be pinned without a libmpv engine
/// (`test/fullscreen_handoff_test.dart`).
///
/// That rule is [zapped]: once an in-player zap has moved the session off the
/// launch channel, **no** resume is correct. Resuming would put the channel
/// the user navigated away from back in the panel — captioned as if it were
/// the one they were just watching — and on an adopted engine it is also the
/// thing still holding a single-connection account's only slot. Wherever the
/// un-zapped session would have brought a preview back, a zapped one
/// **restarts it on the ended channel** instead (stop first, then resolve, for
/// the single-connection reason), so backing out looks the same whether or not
/// the user zapped. It is checked after only the two cases that describe a
/// player which can no longer be used at all.
PreviewReturnAction decidePreviewReturn({
  required bool hotSwapped,
  required bool resumePreviewOnReturn,
  required bool zapped,
  required FullscreenHandoff decision,
  required bool previewHasStream,
}) {
  if (hotSwapped) return PreviewReturnAction.discardPlayer;
  // Phone sheet handoff: nothing shows the preview after fullscreen.
  if (!resumePreviewOnReturn) return PreviewReturnAction.stop;
  final PreviewReturnAction resume;
  if (decision.stopsAndResolvesFresh) {
    resume = PreviewReturnAction.restartSameChannel;
  } else if (decision.seamless && previewHasStream) {
    resume = PreviewReturnAction.resumeAdopted;
  } else if (decision.pausesPreview && previewHasStream) {
    resume = PreviewReturnAction.resumePaused;
  } else {
    resume = PreviewReturnAction.none;
  }
  if (!zapped) return resume;
  // An adopted engine is restarted on the ended channel whether or not the
  // preview still reports a stream. A zap that changed something baked into
  // the engine (a cross-source zap's headers, another source's buffer preset)
  // rebuilds it, and on Android that un-adopts through `previewEvent: lost`,
  // which clears the preview's stream behind the session's back — reading
  // that as "nothing to bring back" left the panel empty after exactly the
  // sessions that zapped furthest.
  if (decision.seamless) return PreviewReturnAction.restartOnEndedChannel;
  return resume == PreviewReturnAction.none
      ? PreviewReturnAction.stop
      : PreviewReturnAction.restartOnEndedChannel;
}

/// Lists a source's channels with in-memory search + category filtering, plus
/// now/next EPG (when the source provides it).
class ChannelListScreen extends StatefulWidget {
  final LibraryRepository repo;

  /// The active source's config, carrying per-source preferences (e.g. hidden
  /// categories). Read for presentation only — browsing filters key off it.
  final SourceConfig config;

  /// All configured sources. Needed by the cross-source Favorites view, which
  /// labels each row with its owning source and builds that source's
  /// repository on demand to play it — see [_ChannelListScreenState._repoFor].
  final SourceStore store;
  final Future<void> Function()? onManageSources;

  /// The active profile's display name (used for the avatar initial) and its
  /// index into the avatar colour palette.
  final String? profileName;
  final int profileColorIndex;

  /// Avatar dropdown callbacks. "Cloud sync" is always wired: an unconfigured
  /// device reaches the "connect a server" form through it. "Change profile"
  /// and "Settings" (global) are available everywhere.
  final VoidCallback? onChangeProfile;
  final VoidCallback? onProfileSettings;
  final VoidCallback? onSettings;

  const ChannelListScreen({
    super.key,
    required this.repo,
    required this.config,
    required this.store,
    this.onManageSources,
    this.profileName,
    this.profileColorIndex = 0,
    this.onChangeProfile,
    this.onProfileSettings,
    this.onSettings,
  });

  @override
  State<ChannelListScreen> createState() => _ChannelListScreenState();
}

class _ChannelListScreenState extends State<ChannelListScreen>
    with WidgetsBindingObserver {
  final _searchController = TextEditingController();

  /// Strings for helpers/getters that run outside a build method while this
  /// screen is mounted (status lines, zap range labels, snackbars).
  AppLocalizations get _l10n => AppLocalizations.of(context);

  ContentKind _tab = ContentKind.live;

  /// The sections **this source** shows, in tab order. Never empty (see
  /// [SourceConfig.visibleSections]); a hidden section is skipped entirely — its
  /// tab, its catalogue and, for Live, its preview pane and EPG refresher.
  ///
  /// Per source, not per app: the choice travels with the profile's source, so a
  /// provider without films does not force an empty Movies tab on the others.
  List<ContentKind> get _visibleTabs => widget.config.visibleSections;

  // Live channel/category/EPG data + load lifecycle live in a controller; the
  // screen keeps the live focus/D-pad state and preview player (see below).
  late LiveController _live;
  // Movies/series browsing state + async ops live in a controller per kind;
  // both persist for the screen's lifetime so state survives tab switches.
  late Map<ContentKind, MediaTabController> _mediaControllers;
  MediaTabController _media(ContentKind kind) => _mediaControllers[kind]!;
  // Favorited item ids per content kind (live channels / movies / series) live
  // in a controller; the "last favorite removed → fall back to All" handling
  // stays here (it's tied to _categoryId / the media controllers).
  late FavoritesController _favorites;

  /// The cross-source Favorites view's rows, and the per-source repositories
  /// built on demand to play them (see [_repoFor]).
  late GlobalFavoritesController _globalFavorites;
  StreamSubscription<void>? _favoritesReplacedSub;
  StreamSubscription<void>? _watchReplacedSub;
  final Map<String, LibraryRepository> _foreignRepos = {};
  String? _categoryId;

  /// Live categories in the **multi-select** filter.
  ///
  /// Empty is the ordinary single-category mode ([_categoryId], null = All,
  /// [kFavoritesCategoryId] = favorites). Two or more ids mean the live list is
  /// the **union** of those categories, and [_categoryId] is null so the
  /// single-category checks read as "no single filter". Tapping a category in
  /// the sidebar (or picking it in the phone sheet) toggles membership; the
  /// "All channels" row clears it. Live only: the media tabs keep one category,
  /// because their cache and paging are keyed per category.
  final Set<String> _liveFilterIds = <String>{};

  /// `multi:` + ids joined by NUL, the encoding a >=2 selection is remembered
  /// with. A single selection stores the plain id, so every older record still
  /// restores exactly as before.
  static const String _kMultiLiveCategoryPrefix = kMultiLiveCategoryPrefix;
  static const String _kLiveCategorySeparator = kLiveCategorySeparator;

  String _query = '';

  bool _resolving = false;
  Timer? _searchTimer;
  // One controller for whichever list/grid is mounted (only one exists per tab),
  // so a tab/category change can jump it back to the top.
  /// This screen owns its own [ScaffoldMessenger] (see [build]) so its
  /// snackbars can't outlive the route and paint over the pushed player.
  ///
  /// That messenger is created *inside* `build`, so it sits **below** this
  /// State's own context — `ScaffoldMessenger.of(context)` from here resolves
  /// to `MaterialApp`'s outer messenger instead, which no longer has a
  /// registered `Scaffold` and trips `assert(_scaffolds.isNotEmpty)` the
  /// moment anything tries to show a snackbar (the double-Back exit prompt was
  /// the first to hit it). Every snackbar this State shows goes through the
  /// key.
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  ScaffoldMessengerState get _messenger => _messengerKey.currentState!;

  final ScrollController _scrollController = ScrollController();
  // The live category sidebar's controller, so the focus coordinator can
  // jump-scroll an off-screen category into build range before focusing it
  // (a bare requestFocus on an unbuilt node silently no-ops).
  final ScrollController _categoryScrollController = ScrollController();
  // Live D-pad focus machinery (nodes, pane routing, down-hold lock, resume
  // bookkeeping) lives in the coordinator; see live_focus_coordinator.dart.
  late final LiveFocusCoordinator _focus;
  // One stable focus node per content-kind tab chip, so a Back-key peel can jump
  // focus straight to the current tab (and detect when focus is already there)
  // instead of arrowing up item by item through a long list — see
  // _handleRootBack. Deliberately plain FocusNodes, not a FocusScope: the whole
  // screen relies on a single flat scope with FocusTraversalGroups so arrow-down
  // flows tabs → toolbar → list, and a nested scope would trap that traversal.
  final Map<ContentKind, FocusNode> _tabFocusNodes = {
    ContentKind.live: RoutedFocusNode('content.tab.live'),
    ContentKind.movie: RoutedFocusNode('content.tab.movie'),
    ContentKind.series: RoutedFocusNode('content.tab.series'),
  };

  /// The AppBar action row's focus target. The AppBar sits outside the body's
  /// traversal group, so "up" from the toolbar cannot walk to it — the screen
  /// names this node instead (see [_focusTabs]).
  late final FocusNode _appBarFocusNode = RoutedFocusNode(
    'content.appbar.action',
  );
  /// The Movies/Series search cell (top of the media body). It gives the
  /// AppBar action row a concrete way down in those tabs just as the live
  /// search cell does, and carries Up back to the tabs/AppBar ceiling.
  late final FocusNode _mediaSearchFocusNode = RoutedFocusNode(
    'content.media.search',
  );
  String? _lastPlayedLiveChannelId;
  // The channel played before the current one — the zap ("last channel")
  // target. Only meaningful within this screen's lifetime.
  String? _previousPlayedLiveChannelId;

  /// Whether this screen instance has already considered restoring the last
  /// channel. One shot per instance, so a manual Reload or a background guide
  /// landing does not yank the cursor back mid-browse.
  bool _resumeAttempted = false;

  /// One shot per screen, like [_resumeAttempted]: the scheduled catalogue
  /// refresh is decided once when the screen mounts for the active source, so a
  /// Reload or a source change inside the same screen does not re-run it.
  bool _autoRefreshAttempted = false;

  /// The last fullscreen session's "last channel" state, handed to the next
  /// session's zap controller. Each session builds its own controller, so
  /// without this the in-player recall key was dead until the user zapped
  /// *inside* the new session. Recorded only for a session whose route was
  /// actually pushed, and dropped with the repository it was played through.
  ZapRecall? _zapRecall;

  /// Where the last fullscreen session **ended**, when its in-player quick list
  /// re-ranged away from the filter this tab launched it with.
  ///
  /// [ZapRecall] carries the range internally, but only exposes the channel;
  /// this is the part the tab needs on return: watch a channel from another
  /// group and Back must land in *that* group, on *that* channel, not in the
  /// group the tab happened to have before the player opened.
  ({String id, String label})? _playedRange;

  /// Records that a channel started playing: this screen's own zap bookkeeping,
  /// and — through the device-local [LastChannelStore] — the next launch.
  ///
  /// [sourceId] is a required argument rather than read off `widget.repo`
  /// because a cross-source row is played through *its own* repository. A
  /// channel id is unique only within a provider, so a record written against
  /// the wrong source would come back as a different channel that happens to
  /// share the id.
  void _notePlayedChannel(String id, {required String sourceId}) {
    if (_lastPlayedLiveChannelId != null && _lastPlayedLiveChannelId != id) {
      _previousPlayedLiveChannelId = _lastPlayedLiveChannelId;
    }
    _lastPlayedLiveChannelId = id;
    unawaited(_rememberLastChannel(sourceId, id));
  }

  /// Deliberately fire-and-forget, and deliberately not cached.
  ///
  /// A keychain that will not answer must not sit between the user and
  /// playback — the next launch then simply starts normally, which is a far
  /// better outcome than a failed play. The profile key is re-read per play
  /// rather than memoised: plays are user-paced and rare, whereas a cached key
  /// would go stale under a profile switch that keeps the same active source
  /// (this screen is keyed on the source id, so such a switch does not
  /// recreate it and nothing else would refresh the value).
  Future<void> _rememberLastChannel(String sourceId, String channelId) async {
    try {
      final profileKey = await LastChannelStore.activeProfileKey();
      await LastChannelStore().write(
        profileKey,
        LastChannel(sourceId: sourceId, channelId: channelId),
      );
    } catch (e) {
      DiagnosticsLog.instance.add(
        'resume',
        'could not record last channel source=$sourceId '
            'reason=${e.runtimeType}',
      );
    }
  }

  // Live preview player + its state live in a controller; the screen keeps the
  // focus-driven preview trigger (below), fullscreen playback, and the phone
  // preview sheet, which drive it.
  late LivePreviewController _preview;

  /// The source config this screen is drawing with.
  ///
  /// Normally [widget.config]. It is local so the category-allowlist migration
  /// below can persist an updated config without waiting for the parent to
  /// rebuild this route: the allowlist must be in force for the catalog the
  /// screen is already holding.
  late SourceConfig _config;

  /// Kinds whose pre-allowlist hidden configuration has been migrated.
  final Set<ContentKind> _allowlistMigratedKinds = {};

  /// A typed channel number was confirmed while the **list** had the D-pad.
  ///
  /// Two surfaces can be showing a channel here, and the jump answers both: the
  /// list itself (the cursor moves, and the group follows if the channel is not
  /// in the current one) and the preview window (retargeted, because a jump that
  /// moved the cursor under a still-running preview would leave the two
  /// disagreeing about what is on screen).
  Future<void> _onNumberCommitted(Channel target) async {
    // A preview is **never audible**, whatever surface started it: a picture
    // the user only pointed at (typed a number for, hovered, or pressed OK on)
    // must not make noise on a television. The preview panel's own mute button
    // is the one way up; nothing here re-derives it.
    await _revealAndPreview(target, muted: true);
  }

  /// Reveals [target] in the list and points the preview at it — the one
  /// implementation behind both the typed-number jump and the start-up resume,
  /// so the two cannot drift on the questions they answer the same way.
  ///
  /// A preview that is *not* running is left alone: on a wide layout the
  /// selection change already arms the desktop auto-preview, and on a TV remote
  /// the preview is deliberate, so a number must not quietly unmute one.
  Future<void> _revealAndPreview(Channel target, {required bool muted}) async {
    if (_resolving) return;
    _revealChannelInList(target);
    if (!_preview.hasPreview) return;
    // Already showing this exact channel: a restart would spend a fresh
    // `create_link` (Stalker's are single-use) and visibly reload a picture
    // that was correct, to answer a selection move. The pair-keyed identity is
    // the whole test — a same-numbered channel in another source is a different
    // channel and does get retargeted.
    if (_isPreviewing(target)) return;
    await _preview.start(
      target,
      from: _repoForChannel(target),
      muted: muted,
      bufferPreset: _bufferPresetForChannel(target),
      aspectLabel: _aspectLabelFor(_configForChannel(target), target.id),
    );
  }

  /// Puts the cursor back on the channel this device was last watching.
  ///
  /// Runs once per screen instance, at the end of the first load, and only when
  /// the source's `autoResumeLastChannel` preference allows it. Three things it
  /// deliberately does *not* do:
  ///
  /// - **It never opens fullscreen.** A launch that drops the user straight
  ///   into a player hides the list they may have wanted, and on a phone or a
  ///   desktop window it looks like a bug. Selection plus a preview says "this
  ///   is where you were" while leaving one press from anywhere else.
  /// - **It never starts a preview on the narrow layout.** There is no preview
  ///   panel there, so the engine would spend a provider connection on video
  ///   nobody can see — and on a single-connection portal that connection is
  ///   the user's, not a spare.
  /// - **It never unmutes.** The preview it starts is muted regardless of
  ///   platform, including Android where a deliberate preview carries audio:
  ///   unprompted sound at launch is a worse failure than a silent picture, and
  ///   OK is one press away.
  ///
  /// The decision itself is [planResumeAction] — a pure function, so the rules
  /// above are tested without a keychain, a widget or a provider. What arrives
  /// here has already been narrowed to a channel the active source owns, which
  /// is why the record's `sourceId` is checked there rather than here.
  Future<void> _maybeResumeLastChannel() async {
    if (_resumeAttempted) return;
    _resumeAttempted = true;
    try {
      final profileKey = await LastChannelStore.activeProfileKey();
      final stored = await LastChannelStore().read(profileKey);
      final channel = stored == null
          ? null
          : _findChannelById(stored.channelId);
      // Guarded before the first `context` use: the keychain reads above are
      // two awaits, so the screen may be gone by now.
      if (!mounted) return;
      final action = planResumeAction(
        enabled: widget.config.autoResumeLastChannel,
        activeSourceId: widget.repo.source.id,
        stored: stored,
        // A channel the list cannot draw cannot be selected at all, and naming
        // one the user cannot see is worse than not resuming — the same
        // requirement the typed-number jump has.
        drawable: channel != null,
        previewVisible: isWideLayout(MediaQuery.sizeOf(context)),
        // Something already playing owns the provider connection; resolving into
        // it would double-connect, which is exactly what the single-connection
        // accounts cannot survive.
        somethingAlreadyPlaying: _resolving || _preview.hasPreview,
      );
      if (!mounted) return;
      DiagnosticsLog.instance.add(
        'resume',
        'start resume action=$action stored=${stored == null ? 'none' : stored.channelId} '
            'found=${channel != null} source=${widget.repo.source.name} '
            'enabled=${widget.config.autoResumeLastChannel}',
      );
      if (action == ResumeAction.none || channel == null) return;
      // **The restored category outranks the resume.** Reaching a channel the
      // current filter does not draw means switching the tab's category (the
      // number-jump planner picks the first group that draws it, usually "All
      // channels"), and doing that seconds after launch makes the remembered
      // category look like it was never restored — the reported "shows my
      // category, then drops to All". The choice is the more deliberate state:
      // the channel is a place the user happened to be, the category is a
      // filter they picked. So resume inside the filter, and skip it otherwise.
      if (!_draws(channel)) {
        DiagnosticsLog.instance.add(
          'resume',
          'start resume kept category=${_categoryId ?? '<all>'} '
              'channel=${channel.id} (not drawn by it)',
        );
        return;
      }
      // Deliberately *not* `_revealAndPreview`: that helper only ever
      // retargets an already-running preview, because a selection move must
      // never start one (see the typed-number jump). The boot resume is the one
      // caller that wants a start — nothing is playing yet, and a picture of
      // where you were is the entire point. `somethingAlreadyPlaying` in the
      // decision above is what guarantees there is nothing to retarget.
      _revealChannelInList(channel);
      if (action == ResumeAction.selectAndPreview) {
        await _preview.start(
          channel,
          from: _repoForChannel(channel),
          muted: true,
          bufferPreset: _bufferPresetForChannel(channel),
          aspectLabel: _aspectLabelFor(_configForChannel(channel), channel.id),
        );
      }
    } catch (e) {
      // Never let a convenience feature take the channel list down with it, and
      // never announce it: the app is fully usable starting normally, so a
      // failed resume is a log line and nothing the user has to act on. A
      // snackbar here would be the first thing on screen at every launch where
      // the keychain misbehaved — a worse bug than the one being reported.
      DiagnosticsLog.instance.add(
        'resume',
        'start resume failed reason=${e.runtimeType} message=${redactText('$e')}',
      );
    }
  }

  /// The scheduled catalogue refresh (per-source `refreshInterval`): once the
  /// first cached load is on screen, decide whether a refresh is due and run it
  /// in the background — live channels and any VOD tab already loaded, **never
  /// the EPG** (see [SourceRefreshInterval]).
  ///
  /// Deliberately after the first [load] rather than replacing it: the cached
  /// catalogue paints immediately and this updates it behind the user, which is
  /// the only ordering that cannot show a spinner on launch. One shot per screen
  /// so a Reload or a source change does not re-run it.
  Future<void> _maybeAutoRefresh() async {
    if (_autoRefreshAttempted) return;
    _autoRefreshAttempted = true;
    final sourceId = widget.repo.source.id;
    final store = SourceRefreshStore();
    DateTime? last;
    try {
      last = await store.lastRefresh(sourceId);
    } catch (_) {
      // Fails to "never refreshed", which [planSourceRefresh] treats as due —
      // the safe direction: a missing record must not disable the feature.
    }
    final interval = widget.config.refreshInterval;
    final due = planSourceRefresh(interval, last, DateTime.now());
    DiagnosticsLog.instance.add(
      'library',
      'auto-refresh check source=${widget.repo.source.name} '
          'interval=${interval.storageValue} '
          'last=${last?.toIso8601String() ?? 'never'} due=$due',
    );
    if (!due || !mounted) return;
    // Channels first, without EPG; then only the VOD tabs the user has actually
    // opened — forcing an untouched tab would download a whole catalogue nobody
    // asked to browse.
    unawaited(_live.refreshCatalog());
    for (final kind in const [ContentKind.movie, ContentKind.series]) {
      if (_media(kind).snapshot != null) {
        _loadMediaTab(kind, forceRefresh: true);
      }
    }
    try {
      await store.setLastRefresh(sourceId, DateTime.now());
    } catch (_) {}
  }

  /// Resets the auto-refresh schedule after a *manual* refresh, so pressing
  /// Refresh does not leave the scheduled one about to fire again a moment later.
  void _noteManualRefresh() {
    unawaited(
      SourceRefreshStore().setLastRefresh(
        widget.repo.source.id,
        DateTime.now(),
      ),
    );
  }

  /// Puts [target] where the cursor can sit on it, and puts the cursor there.
  ///
  /// The live list is a selection model, so a channel it does not draw cannot be
  /// selected at all — the jump has to widen the view first, on the ladder in
  /// `planNumberJumpGroup`. A name search is handled ahead of that and
  /// separately: it is not a group, it is a question the number has just
  /// answered, and leaving it up would hide the answer.
  ///
  /// [takeFocus] is false when this runs for a fullscreen player: the player
  /// route owns the D-pad there, and pulling focus into the list underneath it
  /// would leave the remote with nowhere to send Back.
  ///
  /// **The reveal has to be deferred whenever the group changed, and the
  /// group switch must not schedule its own top-scroll** — two things, one
  /// cause. This list scrolls by `index * extent` arithmetic, so a reveal into a
  /// group that is not on screen yet is measured against the *old* content: the
  /// offset `index * extent` is clamped to the outgoing list's
  /// `maxScrollExtent` and lands at the top, and `_selectCategory`'s post-frame
  /// `jumpTo(0)` would override the reveal anyway — the cursor on the right row
  /// with the viewport parked at the top, which is a jump that looks like it did
  /// nothing. So the cursor moves synchronously (state, preview, and the row's
  /// own selection are all correct immediately) and only the *scroll* waits for
  /// the frame that renders the new group.
  void _revealChannelInList(Channel target, {bool takeFocus = true}) {
    // A number jump that matches a channel and then shows nothing is
    // indistinguishable, from the seat, between "scrolled to the wrong place"
    // and "no view draws it at all" — the cursor and the group are the only
    // difference, and neither is visible. So the whole decision is recorded: a
    // `found=-1` is the loud one, and it is a defect rather than a shrug.
    final groupBefore = _categoryId;
    final queryBefore = _query;
    if (!_draws(target) && _query.trim().isNotEmpty) {
      _searchController.clear();
      _setQuery('');
    }
    var switchedGroup = false;
    if (!_draws(target)) {
      final group = planNumberJumpGroup(
        currentGroupId: _categoryId,
        drawsTarget: (id) => _drawnByGroup(target, id),
        favoritesGroupId: kFavoritesCategoryId,
      );
      if (group != _categoryId) {
        _selectCategory(group, scrollToTop: false);
        switchedGroup = true;
      }
    }
    final index = _visible.indexWhere((c) => c.id == target.id);
    DiagnosticsLog.instance.add(
      'navigation',
      'number jump channel=${target.id} number=${target.number} '
          'group=$groupBefore -> $_categoryId query=${queryBefore.isEmpty ? '' : 'set'} '
          'visible=${_visible.length} index=$index switched=$switchedGroup '
          'extent=${_liveChannelRowExtent().round()} '
          'offset=${_scrollController.hasClients ? _scrollController.offset.round() : -1} '
          'clients=${_scrollController.hasClients}',
    );
    if (index < 0) return;
    // The cursor moves now; the list scrolls after the frame, immediately, in
    // **both** cases. Post-frame so the arithmetic runs against the `itemExtent`
    // the rows were just built with, and un-animated so nothing can cancel it
    // half way — a 140 ms tween across hundreds of rows is a blur, and every
    // rebuild during it (the preview retarget below, a late EPG) abandons the
    // scroll wherever it got to, which is precisely "the channel is selected
    // but off-screen". Logging the settled offset unconditionally is the other
    // half: the old `settled` line only fired on a group switch, so the common
    // case (already in "All channels") logged the *pre*-scroll offset and
    // nothing else, which is why three rounds of guessing could not tell a
    // failed scroll from a successful one.
    _focus.selectChannel(index, reveal: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Whatever the cursor says *now* is what gets revealed, so a second
      // number typed inside the same frame scrolls to the newer target
      // instead of undoing it.
      _focus.revealSelectedChannel(immediate: true);
      DiagnosticsLog.instance.add(
        'navigation',
        'number jump settled index=$index '
            'extent=${_liveChannelRowExtent().round()} '
            'offset=${_scrollController.hasClients ? _scrollController.offset.round() : -1} '
            'max=${_scrollController.hasClients ? _scrollController.position.maxScrollExtent.round() : -1}',
      );
    });
    if (takeFocus) _focus.focusChannels();
  }

  /// Whether the current view draws [target] at all.
  bool _draws(Channel target) => _visible.any((c) => c.id == target.id);

  /// Whether the list *would* draw [target] in [groupId], ignoring the name
  /// search. The predicate `planNumberJumpGroup` ladders over — a
  /// search-ignoring answer, because the search is cleared independently and
  /// must not decide the group.
  bool _drawnByGroup(Channel target, String? groupId) {
    if (groupId == kFavoritesCategoryId) {
      return _isFavorite(ContentKind.live, target.id);
    }
    if (groupId == null) {
      return !_hiddenCategories(ContentKind.live).contains(target.categoryId);
    }
    return target.categoryId == groupId;
  }

  // Focus-debounce for desktop auto-preview (stays here — it's focus timing).
  Timer? _previewTimer;

  // Controller notifications rebuild only the subtrees that read them (via
  // ListenableBuilder in build) — never the whole screen. [_dataListenable] is
  // everything except the preview; the preview's frequent loading/error ticks
  // during channel surfing only rebuild the body.
  //
  // [_focus] is deliberately **not** merged in here: it fires on every D-pad
  // press *and* every focus change, and rebuilding the whole live body for
  // those was the dominant per-frame cost under key auto-repeat. The live body
  // subscribes to the coordinator's narrow slices instead
  // (LiveFocusCoordinator.channelSelection / categorySelection / previewRegion
  // / digitEntry) — see docs/tv-navigation.md.
  late Listenable _dataListenable;
  late Listenable _bodyListenable;

  @override
  void initState() {
    super.initState();
    _config = widget.config;
    // The VOD card shape lives in a global notifier that is toggled from a
    // Settings route pushed *over* this screen, so nothing here rebuilds on its
    // own. The grid listens for its own tiles, but the **page window** is
    // computed above it (rows per screen depend on the card's aspect), so
    // without this a shape change left "Next page" revealing the old number of
    // rows until some unrelated rebuild came along.
    vodCardOrientation.addListener(_onVodCardShapeChanged);
    // The player asks for the guide by bumping this counter (it closes before
    // the list can open anything); see [_openGuideWhenCurrent].
    playerGuideRequests.addListener(_onGuideRequested);
    // Open on the first **visible** section: with Live hidden there is no live
    // catalogue to build and no preview pane to draw.
    _tab = _visibleTabs.first;
    // Controllers **before** the category restore: restoring a multi-category
    // live selection consults the hidden-category allowlist, which resolves the
    // provider's current category ids through `_live` — reading that field first
    // threw `LateInitializationError: Field '_live' has not been initialized`
    // at startup for anyone with several live categories selected.
    _createRepositoryControllers();
    // The live category remembered for this source, read from the boot-time
    // cache so the first build already opens on it — a keychain `await` here
    // would paint "All" for a frame and then jump, and the sidebar cursor would
    // start on the wrong row. The id is only a *candidate* until the catalogue
    // arrives (`_dropUnavailableLiveCategory`): a provider may have renamed or
    // dropped the group since, and the fallback is "All channels".
    _restoreLiveCategory();
    _focus = LiveFocusCoordinator(
      scrollController: _scrollController,
      categoryScrollController: _categoryScrollController,
      visibleChannels: () => _visible,
      allChannels: () => _numberSearchSpace,
      orderedCategoryIds: () => [
        null,
        for (final category in _liveCategoriesForUi) category.id,
      ],
      channelRowExtent: _liveChannelRowExtent,
      channelRowLayout: () => _liveRowLayout,
      categoryRowExtent: _liveCategoryRowExtent,
      isWide: _isWide,
      isMounted: () => mounted,
      onChannelSelectionChanged: _onChannelSelectionChanged,
      // **OK switches, a held OK adds.** The row used to toggle into the union
      // on a single press, so "watch Sports" turned into "All + Sports" and the
      // checkmark appeared for a filter the viewer never asked for.
      onCategoryActivated: (id) => _selectCategory(id),
      onCategoryToggled: _toggleLiveCategory,
      onPlayChannel: _play,
      onToggleFavorite: (channel) =>
          unawaited(_toggleFavorite(ContentKind.live, channel.id)),
      onNumberCommitted: (channel) => unawaited(_onNumberCommitted(channel)),
      onFocusTabs: _focusTabs,
      // The coordinator has no `BuildContext`, so it can't reach `appMotion`
      // itself — this callback is how the list reveal honours "remove
      // animations". Lazily evaluated (same shape as `isWide`/`isMounted`), so
      // reading `MediaQuery` here is safe despite running in `initState`.
      reduceMotion: () => mounted && MediaQuery.disableAnimationsOf(context),
    );
    _bodyListenable = Listenable.merge([_dataListenable, _preview]);
    WidgetsBinding.instance.addObserver(this);
    silenceRequest.addListener(_onSilenceRequested);
    resumeRequest.addListener(_onResumeRequested);
    alwaysOnTopEnabled.addListener(_syncAlwaysOnTop);
    // The scheduled catalogue refresh runs *after* the cached one is in hand,
    // never instead of it: a launch must paint the cached list immediately, and
    // a background refresh must not be able to delay or blank it.
    // With Live hidden there is no live catalogue to fetch, and the EPG
    // refreshers only feed the live sidebar and badges: open straight into the
    // first visible section instead.
    if (_tab == ContentKind.live) {
      unawaited(
        _loadLive().whenComplete(() {
          if (mounted) unawaited(_maybeAutoRefresh());
        }),
      );
      _live.startEpgRefresh();
      _globalFavorites.startEpgRefresh();
    } else {
      _loadMediaTab(_tab);
      unawaited(_maybeAutoRefresh());
    }
  }

  void _createRepositoryControllers() {
    _live = LiveController(repo: widget.repo);
    _preview = LivePreviewController(repo: widget.repo, onError: _showSnack);
    _favorites = FavoritesController(repo: widget.repo);
    _mediaControllers = {
      for (final kind in const [ContentKind.movie, ContentKind.series])
        kind: MediaTabController(
          kind: kind,
          repo: widget.repo,
          refreshInterval: widget.config.refreshInterval,
          onEnrichError: _showSnack,
        ),
    };
    for (final controller in _mediaControllers.values) {
      controller.scrollController.addListener(
        () => _maybeAutoLoadMedia(controller.kind),
      );
    }
    _globalFavorites = GlobalFavoritesController(
      db: widget.repo.db,
      store: widget.store,
    );
    // A cloud pull rewrites favorites without going through any controller, and
    // now runs unattended (launch/resume). Re-read both sets when it does, or
    // the stars on screen keep showing the pre-pull state.
    _favoritesReplacedSub = widget.repo.db.favoritesReplaced.listen((_) {
      if (!mounted) return;
      unawaited(_loadFavorites(ContentKind.live));
      unawaited(_globalFavorites.load());
    });
    // Same for watch state: a pull rewrites resume points and watched marks
    // behind the UI, so the Continue watching rail and the card progress bars
    // have to re-read. The rail is the visible half; `loadContinueWatching`
    // republishes the bar map too.
    _watchReplacedSub = widget.repo.db.watchReplaced.listen((_) {
      if (!mounted) return;
      for (final controller in _mediaControllers.values) {
        unawaited(controller.loadContinueWatching());
      }
    });
    _dataListenable = Listenable.merge([
      _live,
      _favorites,
      _globalFavorites,
      ..._mediaControllers.values,
    ]);
  }

  /// The repository that owns [sourceId] — the active one where it matches,
  /// otherwise a lightweight repository built on demand for a cross-source
  /// favorite and cached for this screen's lifetime.
  ///
  /// No metadata providers: these exist only to resolve and play a live
  /// channel, never to browse or enrich a catalog. Each one owns a [Source]
  /// (its provider client), so [_disposeForeignRepos] must dispose them.
  /// Takes the [SourceConfig] rather than looking one up by id: the caller
  /// already holds the row's own config, and a lookup here could throw if the
  /// cross-source list were reloaded between choosing a row and playing it.
  LibraryRepository _repoFor(SourceConfig config) {
    if (config.id == widget.repo.source.id) return widget.repo;
    return _foreignRepos.putIfAbsent(
      config.id,
      () => LibraryRepository(
        source: config.build(),
        db: widget.repo.db,
        metadataProviders: const [],
        autoEnrichMetadata: false,
      ),
    );
  }

  /// Remembers [label] as this source's aspect mode.
  ///
  /// Per *owning* source for a cross-source favorite, matching every other
  /// per-source lever (repository, EPG, buffering, reconnect) — a foreign row's
  /// framing belongs to its own provider, not to whichever source happens to be
  /// active.
  ///
  /// A label this build doesn't know is dropped rather than stored: it could
  /// only come from a newer build, and persisting it would keep handing this
  /// one a mode it cannot select.
  /// Per-item aspect pins chosen this session, keyed by source id then item id
  /// (a channel id, or a media item id for VOD).
  ///
  /// The [SourceConfig] objects this screen plays from are immutable and never
  /// reloaded, so without this overlay the next open — and every zap, which
  /// re-reads `aspectLabelFor` — would be handed the **previous** label until
  /// the app restarted. That is exactly the "it keeps resetting to Stretch"
  /// report.
  final Map<String, Map<String, String>> _aspectPins = {};

  /// The pin for [itemKey], this session's choice first, then the stored one.
  String? _aspectPinFor(SourceConfig config, String itemKey) =>
      _aspectPins[config.id]?[itemKey] ?? config.aspectPinFor(itemKey);

  /// Whether [itemKey] is framed by its own pin rather than the global mode.
  bool _aspectPinnedFor(SourceConfig config, String itemKey) =>
      _aspectPinFor(config, itemKey) != null;

  /// The label to open [itemKey] with: its pin, else the device-wide mode
  /// (null, "never chosen", lets the player pick the platform default).
  String? _aspectLabelFor(SourceConfig config, String itemKey) =>
      _aspectPinFor(config, itemKey) ?? playerAspectLabel.value;

  /// Saves the device-wide mode chosen by a short press.
  void _persistGlobalAspect(String label) {
    playerAspectLabel.value = label;
    unawaited(const AppSettingsStore().setPlayerAspectMode(label));
    _syncPreviewAspect();
  }

  /// Hands a framing change to the **running** preview.
  ///
  /// The player's aspect chip reports back through these persist paths, and the
  /// panel underneath keeps its preview alive across the fullscreen trip (the
  /// engine is handed over, not rebuilt). Without this the picture came back
  /// from fullscreen framed the old way until the next channel change.
  void _syncPreviewAspect() {
    final id = _preview.channelId;
    if (id == null) return;
    final channel = _findChannelById(id);
    if (channel == null) return;
    _preview.setAspectLabel(_aspectLabelFor(_configForChannel(channel), id));
  }

  /// Pins [label] to [itemKey] in [owner]'s settings, or clears the pin when
  /// null ("Use global").
  ///
  /// Saved against the *stored* config rather than [owner]: that object can be
  /// as old as this screen, and writing it back would undo a setting changed
  /// elsewhere since (the buffer preset, the dwell time).
  Future<void> _persistAspectPin(
    SourceConfig owner,
    String itemKey,
    String? label,
  ) async {
    if (label != null && aspectModeIndexOf(label) < 0) return;
    final pins = _aspectPins.putIfAbsent(owner.id, () => <String, String>{});
    if (label == null) {
      pins.remove(itemKey);
    } else {
      pins[itemKey] = label;
    }
    if (pins.isEmpty) _aspectPins.remove(owner.id);
    _syncPreviewAspect();

    SourceConfig? fresh;
    for (final config in await widget.store.list()) {
      if (config.id == owner.id) {
        fresh = config;
        break;
      }
    }
    if (fresh == null) return;
    await widget.store.save(
      fresh.copyWith(settings: fresh.settingsWithAspectPin(itemKey, label)),
    );
  }

  /// Writes a zap pace chosen **in the player** onto [owner]'s settings.
  ///
  /// Stored like every other per-source setting: the default is kept by
  /// **removing** the key, so a source that never touched it keeps a
  /// byte-identical `settings` blob (see `SourceConfig.channelDwell`). A shared
  /// save path with the Settings tile, so the two cannot drift.
  Future<void> _persistChannelDwell(
    SourceConfig owner,
    ChannelDwell dwell,
  ) async {
    if (owner.channelDwellSeconds == dwell.seconds) return;
    final settings = Map<String, dynamic>.from(owner.settings);
    if (dwell == kDefaultChannelDwell) {
      settings.remove('channelDwellSeconds');
    } else {
      settings['channelDwellSeconds'] = dwell.seconds;
    }
    await widget.store.save(owner.copyWith(settings: settings));
  }

  /// The [SourceConfig] that owns [channel] — the active source's, or a
  /// cross-source favorite's own.
  SourceConfig _configForChannel(Channel channel) =>
      _crossSourceFavoriteFor(channel)?.config ?? _config;

  /// Stops a preview whose channel the **current profile no longer offers**.
  ///
  /// A profile switch (or a source-settings reload) hands this screen a new
  /// config while the preview keeps the stream it was started on — the
  /// catalogue path never re-evaluates it, so a channel whose category was just
  /// disabled stayed visible in the pane, and because a deliberate Android
  /// preview carries audio, its sound stayed too. Played again by the next OK;
  /// dropping it is the honest state, not a silent lie about the filter.
  ///
  /// Names the owning source's config, not the active one: a cross-source
  /// favourite previews under its **own** hidden-category list.
  void _dropPreviewIfFiltered() {
    final previewed = _preview.channelId;
    if (previewed == null) return;
    final channel = _findChannelById(previewed);
    final config = channel == null ? null : _configForChannel(channel);
    final hidden = config?.hiddenCategoryIds(ContentKind.live) ?? const <String>{};
    final visible = config?.visibleCategoryIds(ContentKind.live);
    if (channel != null) {
      final categoryId = channel.categoryId;
      // A channel with no category id cannot be matched by a category filter;
      // it was visible before and stays visible.
      if (categoryId == null) return;
      if (!isCategoryHidden(
        hidden: hidden,
        visible: visible,
        id: categoryId,
      )) {
        return;
      }
    }
    unawaited(_preview.stop(clearSelection: true));
  }

  /// The buffering preset of the source that *owns* [channel].
  ///
  /// Mirrors [_repoForChannel]: a cross-source favorite plays through its own
  /// source's repository, so it must play with its own source's buffering too
  /// — reading the active source's would apply one provider's setting to
  /// another provider's stream.
  BufferPreset _bufferPresetForChannel(Channel channel) {
    final cross = _crossSourceFavoriteFor(channel);
    return bufferPresetFromName(
      (cross?.config ?? widget.config).bufferPresetName,
    );
  }

  /// The repository that owns [channel] *in the current view* — the active
  /// source's, or a cross-source favorite's owning source.
  ///
  /// Cheap outside the cross-source view: [_crossSourceFavoriteFor] returns
  /// null unless that category is selected.
  LibraryRepository _repoForChannel(Channel channel) {
    final cross = _crossSourceFavoriteFor(channel);
    return cross == null ? widget.repo : _repoFor(cross.config);
  }

  /// Whether the preview is showing (or loading) [channel] — asked with the
  /// owning source attached.
  ///
  /// Every one of these comparisons used to be `_preview.channelId ==
  /// channel.id`, which was sound only while the preview was guaranteed to be
  /// the active source's. Now that a cross-source favorite can preview, a bare
  /// id match can be a *different provider's* channel that happens to share it
  /// — and the consequences are all silent: going fullscreen on the wrong
  /// stream, suppressing a hover re-arm that should have fired, locking the
  /// panel to the wrong row.
  /// The id of the source that owns [channel] in the current view — **without
  /// building anything.**
  ///
  /// Deliberately not `_repoForChannel(channel).source.id`. That constructs a
  /// `LibraryRepository` *and* a live provider client as a side effect, and
  /// this is reached from `ListView.builder`'s item builder: scrolling the
  /// cross-source list would instantiate a provider client for every source
  /// whose row came into view, for channels the user never plays. Worse,
  /// `SourceConfig.build()` null-asserts its credential fields, so a
  /// credential-less source (an E2EE-locked device, or a cloud-pulled source
  /// whose secrets haven't arrived) would throw *inside build* and take the
  /// whole channel list down with it — where the play path catches the same
  /// throw and shows a snackbar.
  String _sourceIdForChannel(Channel channel) =>
      _crossSourceFavoriteFor(channel)?.sourceId ?? widget.repo.source.id;

  bool _isPreviewing(Channel channel) =>
      _preview.isPreviewing(_sourceIdForChannel(channel), channel.id);

  /// Pauses the preview around a pushed, non-playing screen and resumes it on
  /// return, so a settings/help/diagnostics detour doesn't cost the user the
  /// channel they were previewing. If the screen changed the catalog — the
  /// repository was rebuilt, disposing the preview — restart it on the same
  /// channel (re-resolved against the current catalog, so a removed or
  /// re-sourced channel isn't revived by id).
  Future<void> _withPreviewPaused(Future<void> Function() open) async {
    final channelId = _preview.channelId;
    final wasMuted = _preview.isMuted;
    if (channelId != null) unawaited(_preview.pause());
    await open();
    if (!mounted || channelId == null) return;
    final channel = _findChannelById(channelId);
    if (channel == null) return;
    if (_preview.channelId == channel.id && _preview.stream != null) {
      unawaited(_preview.play());
    } else {
      unawaited(
        _preview.start(
          channel,
          from: _repoForChannel(channel),
          muted: wasMuted,
          bufferPreset: _bufferPresetForChannel(channel),
          aspectLabel: _aspectLabelFor(_configForChannel(channel), channel.id),
        ),
      );
    }
  }

  Future<void> _disposeForeignRepos() async {
    final repos = _foreignRepos.values.toList();
    _foreignRepos.clear();
    for (final repo in repos) {
      await repo.source.dispose();
    }
  }

  void _disposeRepositoryControllers() {
    unawaited(_favoritesReplacedSub?.cancel() ?? Future<void>.value());
    _favoritesReplacedSub = null;
    unawaited(_watchReplacedSub?.cancel() ?? Future<void>.value());
    _watchReplacedSub = null;
    _live.dispose();
    _preview.dispose();
    _favorites.dispose();
    _globalFavorites.dispose();
    // Fire-and-forget: each foreign repository owns a provider client whose
    // dispose is async, and neither `dispose()` nor the source-change rebuild
    // can await. Nothing reads them again — the map is cleared synchronously.
    unawaited(_disposeForeignRepos());
    for (final controller in _mediaControllers.values) {
      controller.dispose();
    }
  }

  /// The app going to the background (home button, back-exit, launcher) must
  /// not leave the preview engine running — its audio would keep playing
  /// behind the launcher (the shared native engine outlives the Flutter UI).
  /// `hidden` is the state Windows reaches when the window is hidden to the
  /// tray (docs/player.md "Windows tray icon"); `paused` covers the mobile
  /// background. Both stop the preview. Skipped while a fullscreen playback
  /// handoff is in flight ([_resolving] spans the whole player push): launching
  /// the native player also backgrounds this screen's lifecycle, and an adopted
  /// preview engine must keep playing through it.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final backgrounded =
        state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    if (!backgrounded) return;
    if (_resolving) return;
    if (_preview.channelId != null) {
      DiagnosticsLog.instance.add(
        'library',
        'lifecycle ${state.name}: preview stop',
      );
      unawaited(_preview.stop(clearSelection: true));
    }
  }

  /// The boss key / hide-to-tray signal (docs/player.md "System tray icon").
  /// The runner raises it directly because the Windows `hidden` lifecycle never
  /// fires for a `SW_HIDE`, so this is the reliable path to silence the preview.
  /// Paused, not stopped: a pause keeps the frozen frame and the selection, so
  /// the restore leg can resume it instead of leaving a blank panel.
  void _onSilenceRequested() {
    if (_preview.channelId != null || _preview.nativeActive) {
      DiagnosticsLog.instance.add(
        'library',
        'silence requested: preview pause',
      );
      unawaited(_preview.pause());
    }
  }

  /// The restore-from-tray leg: resume the preview the hide paused. Raised by
  /// the runner's `trayShown` event, because the Windows `resumed` lifecycle is
  /// as unreliable as `hidden` was for the hide.
  void _onResumeRequested() {
    if (_preview.channelId != null) {
      DiagnosticsLog.instance.add('library', 'resume requested: preview play');
      unawaited(_preview.play());
    }
  }

  /// Applies the always-on-top style to match the current playback state and
  /// the persisted preference. The window is raised **only while fullscreen is
  /// up** (`_resolving` spans the whole player route) and dropped back to
  /// normal the moment it closes; the windowed preview deliberately does not
  /// raise it. Idempotent: the native call is skipped when the state is
  /// unchanged, and it starts at [false] — a screen with nothing playing is
  /// already in the normal state, so mounting one must not touch the window
  /// style at all (or log a transition that never happened).
  bool _lastAlwaysOnTopApplied = false;

  void _syncAlwaysOnTop() {
    if (!Platform.isWindows) return;
    final onTop = alwaysOnTopEnabled.value && _resolving;
    if (onTop == _lastAlwaysOnTopApplied) return;
    _lastAlwaysOnTopApplied = onTop;
    DiagnosticsLog.instance.add(
      'library',
      'always-on-top ${onTop ? 'on' : 'off'} fullscreen=$_resolving',
    );
    unawaited(applyAlwaysOnTop(onTop));
  }

  /// Load live channels (via the controller) plus the focus-node prune and
  /// favorites, which stay in the screen.
  Future<void> _loadLive({bool forceRefresh = false}) async {
    if (forceRefresh) _noteManualRefresh();
    await _live.load(forceRefresh: forceRefresh);
    if (!mounted) return;
    await _migrateCategoryAllowlists();
    if (!mounted) return;
    _focus.clampSelection();
    await _loadFavorites(ContentKind.live);
    if (!mounted) return;
    // Cross-source rows come from the cache, not from this source's load, so
    // this neither waits on nor blocks the active catalog.
    await _globalFavorites.load();
    // The remembered category is settled *before* the last-channel resume, in
    // that order on purpose: the resume runs against the filter the launch
    // restored, so a stored channel that this category also lists is revealed
    // inside it, and only a channel from another group moves the filter. Doing
    // it the other way round let a late category switch reset the cursor to the
    // top and throw the resumed row away.
    if (mounted) _dropUnavailableLiveCategory();
    if (mounted) _ensureCrossSourceCategoryStillOffered();
    // After everything the resume needs is in: the catalog, the favorites that
    // decide what a view may draw, the cross-source index, and the category
    // filter above. Guarded to the first load by `_resumeAttempted`, so a Reload
    // or a source change inside this same screen does not re-run it.
    if (mounted) unawaited(_maybeResumeLastChannel());
  }

  @override
  void didUpdateWidget(covariant ChannelListScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.config, widget.config)) {
      _config = widget.config;
      _allowlistMigratedKinds.clear();
    }
    if (!identical(old.repo, widget.repo)) {
      _previewTimer?.cancel();
      _previewTimer = null;
      _disposeRepositoryControllers();
      _createRepositoryControllers();
      _bodyListenable = Listenable.merge([_dataListenable, _preview]);
      _visibleKey = null;
      _visibleCache = null;
      _visibleMediaKey = null;
      _visibleMediaCache = null;
      _channelsByIdKey = null;
      _channelsByIdCache = null;
      _crossSourceIndexKey = null;
      _crossSourceIndexCache = null;
      _focus.resetChannelSelection();
      _zapRecall = null;
      // A different source has its own remembered category (ids are the
      // provider's), so the previous one must not leak into it.
      _restoreLiveCategory();
      if (_visibleTabs.contains(ContentKind.live)) {
        _loadLive();
        _live.startEpgRefresh();
        _globalFavorites.startEpgRefresh();
      }
      if (_tab != ContentKind.live) {
        _loadMediaTab(_tab);
      }
    }
    // Source settings may have changed while we were away (the config is a fresh
    // object after a reload). If the category currently selected was just
    // disabled, fall back to "All" so we don't show an empty, unselectable view.
    if (!identical(old.config, widget.config)) {
      // **Sections are per source.** They are edited on a pushed route (Source
      // settings), so this screen only learns about a newly hidden section when
      // the rebuild that follows the pop arrives — and the tab the viewer is on
      // may be exactly the one that just went away.
      if (!_visibleTabs.contains(_tab)) {
        _selectTab(_visibleTabs.first);
      }
      if (_hiddenCategories(ContentKind.live).contains(_categoryId)) {
        _categoryId = null;
        unawaited(_rememberLiveCategory(null));
      }
      for (final kind in const [ContentKind.movie, ContentKind.series]) {
        if (_hiddenCategories(kind).contains(_media(kind).categoryId)) {
          _loadMediaTab(
            kind,
            category: null,
            switchCategory: true,
            explicitAll: false,
          );
        }
      }
      // The catalogue reloads around a filter change; the preview does not, so
      // a channel the new profile hides would keep playing in the pane.
      _dropPreviewIfFiltered();
    }
  }

  void _showSnack(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Load a media tab and its favorites together (favorites live in the parent,
  /// not the controller). [category] optionally switches category first.
  void _loadMediaTab(
    ContentKind kind, {
    String? category,
    bool switchCategory = false,
    bool explicitAll = true,
    bool forceRefresh = false,
  }) {
    final controller = _media(kind);
    if (forceRefresh) _noteManualRefresh();
    // A dataset-replacing load starts at the top: revealing a window from the
    // previous arrangement makes no sense against the new one.
    _mediaDisplayPages.remove(kind);
    _clearMediaJumpTarget(kind);
    if (switchCategory) {
      unawaited(controller.setCategory(category, explicitAll: explicitAll));
    } else {
      unawaited(controller.load(forceRefresh: forceRefresh));
    }
    unawaited(_loadFavorites(kind));
  }

  /// Records the window the VOD view actually drew, and — on a touch layout —
  /// keeps revealing pages until that window fills the viewport.
  ///
  /// The report is the only signal that arrives when the content is *shorter*
  /// than the viewport: with no scrollable range the scroll listener never
  /// fires, and the tab used to dead-end on page 1 (one card on screen, and no
  /// "Next page" button on touch). Growth terminates: each reveal adds a page,
  /// and the check stops the moment `extentAfter > 400` or the catalogue is
  /// exhausted.
  void _onMediaWindowShown(ContentKind kind, int count) {
    _media(kind).noteShownCount(count);
    _maybeAutoLoadMedia(kind, fill: true);
    // The first build with a loaded catalog is also when the category
    // allowlist can be seeded for an existing hidden configuration.
    unawaited(_migrateCategoryAllowlists());
  }

  /// Android/pointer infinite scroll: when the last visible card is close, the
  /// next window is revealed (and the next provider page fetched, when the tab
  /// is provider-paged) without waiting for the "Next page" button. The button
  /// stays as a keyboard/D-pad fallback, but a finger never has to find it.
  ///
  /// [fill] is the window-report path (see [_onMediaWindowShown]): it skips the
  /// 500 ms scroll throttle, because a window that does not fill the viewport
  /// has **no scrollable range** and would otherwise stop at whatever the
  /// throttle happened to allow. Growth is monotonic — every call reveals one
  /// more page — so the loop ends when the content overflows the viewport or the
  /// catalogue runs out.
  void _maybeAutoLoadMedia(ContentKind kind, {bool fill = false}) {
    if (!mounted) return;
    if (!_mediaAutoLoadScheduled.add(kind)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mediaAutoLoadScheduled.remove(kind);
      if (mounted) _runAutoLoadMedia(kind, fill: fill);
    });
  }

  /// Reveal-on-scroll runs everywhere **except a television**: a TV has no
  /// scroll gesture, and its paging is the D-pad's Down on the last row
  /// (`MediaTabView.downPagerFor`). Desktop is included now that the "Next
  /// page" control is gone — a mouse user's only way to ask for more is to
  /// scroll to the bottom.
  bool get _autoLoadMediaOnScroll => !isTelevision;

  void _runAutoLoadMedia(ContentKind kind, {bool fill = false}) {
    if (!_autoLoadMediaOnScroll) return;
    final controller = _media(kind);
    final snap = controller.snapshot;
    if (snap == null || controller.loading || controller.loadingMore) return;
    final scroll = controller.scrollController;
    if (!scroll.hasClients || scroll.position.extentAfter > 400) return;
    final visibleCount = _visibleMedia(kind).length;
    if (controller.shownCountFloor >= visibleCount &&
        !mediaSnapshotHasMore(
          hasMore: snap.hasMore,
          hasMoreItems: snap.hasMoreItems,
        )) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!fill && now - (_mediaAutoLoadAt[kind] ?? 0) < 500) return;
    _mediaAutoLoadAt[kind] = now;
    // The loaded window **is** the visible list on touch/desktop (the screen
    // passes `kAllMediaPages`), so there is no screen-shaped display window to
    // reveal here. The only "more" is the next window/page, and it is fetched
    // when the scroll position reaches its real end. Revealing one screen per
    // scroll event is what dead-ended the list at the bottom - the user had to
    // nudge it up and down to get another event - and fetching a whole window
    // per swipe.
    if (mediaSnapshotHasMore(
      hasMore: snap.hasMore,
      hasMoreItems: snap.hasMoreItems,
    )) {
      unawaited(controller.loadMore());
    }
  }

  /// One "Load more" press: the next screenful.
  ///
  /// Since the catalogue is loaded whole (see [MediaTabView.displayPages]),
  /// revealing is usually a pure display step. But a provider-order tab still
  /// fetches a page at a time, so when the controller genuinely has unfetched
  /// pages this also pulls the next one — otherwise the revealed window would
  /// run past what has been fetched and the gesture would do nothing.
  void _mediaLoadMore(ContentKind kind) {
    final controller = _media(kind);
    final snap = controller.snapshot;
    if (snap == null) return;
    // A page already in flight owns the next window: one press, one page.
    if (controller.loadingMore) return;
    // The gesture (Down on the last row, or the scroll listener) reveals one
    // more screenful, and pulls the next page of whatever backs the tab: a
    // cached window (a sorted tab) or a provider page (As provided). Both are
    // "more", and the reveal must not stall at the loaded window's end.
    setState(() {
      _mediaDisplayPages[kind] = (_mediaDisplayPages[kind] ?? 1) + 1;
    });
    if (mediaSnapshotHasMore(
      hasMore: snap.hasMore,
      hasMoreItems: snap.hasMoreItems,
    )) {
      unawaited(controller.loadMore());
    }
  }

  /// The grid's sort dropdown: re-sorts and resets the display window.
  void _setMediaSort(ContentKind kind, MediaSort sort) {
    if (_media(kind).sort == sort) return;
    _mediaDisplayPages.remove(kind);
    _clearMediaJumpTarget(kind);
    _media(kind).setSort(sort);
  }

  void _toggleHideWatched(ContentKind kind) {
    if (kind != ContentKind.movie) return;
    final controller = _media(kind);
    _mediaDisplayPages.remove(kind);
    _clearMediaJumpTarget(kind);
    controller.setHideWatched(!controller.hideWatched);
  }

  void _showWatchedMedia(ContentKind kind) {
    final controller = _media(kind);
    if (!controller.hideWatched) return;
    _mediaDisplayPages.remove(kind);
    _clearMediaJumpTarget(kind);
    controller.setHideWatched(false);
  }

  void _jumpToFirstUnwatched(ContentKind kind) {
    final controller = _media(kind);
    final visible = _visibleMedia(kind);
    final target = firstUnwatchedMedia(visible, controller.resumeProgress);
    if (target == null) {
      _showSnack(_l10n.mediaNoUnwatchedMovies);
      return;
    }
    final index = visible.indexWhere((item) => item.id == target.id);
    if (index < 0) return;
    setState(() {
      _mediaJumpTargets[kind] = target.id;
      _mediaJumpTargetIndexes[kind] = index;
    });
  }

  void _mediaJumpRevealed(ContentKind kind, int screen) {
    final index = _mediaJumpTargetIndexes[kind];
    if (index == null || screen <= 0) return;
    final pages = ((index + 1) / screen).ceil();
    if (pages <= (_mediaDisplayPages[kind] ?? 1)) return;
    setState(() => _mediaDisplayPages[kind] = pages);
  }

  /// A VOD card-shape toggle changed how tall a cell is, and therefore how many
  /// rows make a "page". Rebuild so the window is recomputed from the new shape
  /// instead of keeping the old row count.
  void _onVodCardShapeChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    vodCardOrientation.removeListener(_onVodCardShapeChanged);
    playerGuideRequests.removeListener(_onGuideRequested);
    alwaysOnTopEnabled.removeListener(_syncAlwaysOnTop);
    resumeRequest.removeListener(_onResumeRequested);
    silenceRequest.removeListener(_onSilenceRequested);
    WidgetsBinding.instance.removeObserver(this);
    _disposeRepositoryControllers();
    _searchTimer?.cancel();
    _previewTimer?.cancel();
    _focus.dispose();
    _appBarFocusNode.dispose();
    _mediaSearchFocusNode.dispose();
    for (final node in _tabFocusNodes.values) {
      node.dispose();
    }
    for (final node in _mediaJumpFocus.values) {
      node.dispose();
    }
    _searchController.dispose();
    _scrollController.dispose();
    _categoryScrollController.dispose();
    super.dispose();
  }

  /// Whether previews are *deliberate* on this platform. On Android (phone + TV)
  /// they are: a preview starts only on an explicit OK press (TV split-pane) or
  /// long-press (phone), is **silent** like every other preview, and — once
  /// running — stays **locked** to that channel. D-pad focus moving around never
  /// starts, stops, or retargets a preview; only pressing OK on a different
  /// channel switches it. On desktop previews are *not* deliberate: they
  /// auto-start muted, mouse-hover style, after a short focus debounce (the
  /// branch at the end of [_onChannelSelectionChanged]).
  bool get _deliberatePreview => Platform.isAndroid;

  void _onChannelSelectionChanged(Channel channel, bool hasFocus) {
    if (!hasFocus) {
      if (!_deliberatePreview && _isPreviewing(channel)) {
        _previewTimer?.cancel();
      }
      return;
    }

    if (_deliberatePreview) {
      // Android (TV/phone): the preview requires an explicit OK/Enter press to
      // start and to switch channels. Focus alone never starts, stops, or
      // retargets a preview — it stays locked to the channel it was started on
      // until the user presses OK on a different one.
      return;
    }

    _previewTimer?.cancel();

    // A narrow layout has no preview pane, so there is nothing to arm: the
    // timer would fire 500 ms later into its own `isWide` guard and do
    // nothing. Skipping it here also keeps a programmatic reveal (the start-up
    // resume, a typed number) from leaving a pending timer behind when the
    // screen goes away inside that window.
    if (!_isWide()) return;

    // Debounce for 500ms (desktop mouse/keyboard).
    _previewTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      // Never (re)start a preview while a fullscreen open/playback is in
      // flight (_resolving spans the whole player push): the Linux native
      // path stops the preview to free its provider connection, and a hover
      // re-arm here would open a second connection behind the player.
      if (_resolving) return;
      // Already previewing (or resolving) this exact channel — a hover
      // re-arm would pointlessly burn another create_link (tokens are
      // single-use; portals may rate-limit).
      if (_isPreviewing(channel) &&
          (_preview.stream != null || _preview.loading)) {
        return;
      }
      final isWide = isWideLayout(MediaQuery.sizeOf(context));
      if (isWide && _tab == ContentKind.live) {
        _preview.start(
          channel,
          from: _repoForChannel(channel),
          bufferPreset: _bufferPresetForChannel(channel),
          aspectLabel: _aspectLabelFor(_configForChannel(channel), channel.id),
        );
      }
    });
  }

  Channel? _findChannelById(String id) => _channelsById[id];

  void _restoreListFocusAfterPlayback() {
    // Consumed unconditionally: a session that ended while another route
    // owned the return (the EPG grid case below) must not leave its range
    // waiting to re-filter the tab on some later, unrelated return.
    final played = _playedRange;
    _playedRange = null;
    var retries = 0;
    void attempt() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Only the visible top route may own the D-pad. When playback was
        // launched from a *pushed* route (e.g. the EPG grid), that route is
        // still on top after the player pops — requesting focus on the covered
        // channel list here would steal primaryFocus cross-route (FocusManager
        // has no notion of routes) and leave the visible screen's D-pad dead.
        // Flutter's own route focus restoration re-focuses that route's node.
        // A zero-duration player pop can still report the list as not-current
        // for a frame or two; retry briefly so the list gets focus back
        // instead of stranding keyboard shortcuts (MENU/F10) on the list.
        if (ModalRoute.of(context)?.isCurrent == false) {
          if (retries++ < 6) attempt();
          return;
        }
        if (_tab == ContentKind.live) {
        // Back from a session whose quick list re-ranged: land in the group the
        // user was actually watching, then restore the row. Without this the
        // tab stayed on the filter it had *before* the player opened, and the
        // watched channel — not drawn by it — was replaced by the first row of
        // the old group, which reads as "Back went to the wrong place".
        if (played != null) {
          final target = liveTabCategoryForZapRange(played.id);
          if (target != null && target.startsWith(kMultiLiveCategoryPrefix)) {
            // The session was re-ranged to a **union** in the quick list. It is
            // not a provider category, so it is restored through the multi-select
            // path rather than as one id — otherwise the tab stayed on whatever
            // single category it showed before, which does not draw the channel.
            final ids = multiLiveCategoryIds(target);
            final offered = ids.every(
              (id) => _liveCategoriesForUi.any((category) => category.id == id),
            );
            final current =
                ids.length == _liveFilterIds.length &&
                ids.every(_liveFilterIds.contains);
            if (offered && !current) {
              _applyLiveSelection(ids.toSet(), scrollToTop: false);
            }
          } else {
            final offered =
                target == null ||
                target == kAllSourcesFavoritesCategoryId ||
                _liveCategoriesForUi.any((category) => category.id == target);
            if (offered && target != _categoryId) {
              _selectCategory(target, scrollToTop: false);
            }
          }
        }
        _focus.restoreSelectionToChannel(_lastPlayedLiveChannelId);
        return;
      }
        if (_tab == ContentKind.movie || _tab == ContentKind.series) {
          if (_visibleMedia(_tab).isEmpty) return;
          _media(_tab).firstFocusNode.requestFocus();
        }
      });
    }

    attempt();
  }

  /// Modal routes normally restore focus, but that restoration is timing
  /// dependent when a sheet rebuilds the lazy list behind it. Keep an explicit
  /// handle to the browsing target and restore it after ordinary dismissal.
  /// A sheet action that immediately opens playback is excluded; the player
  /// return path owns focus in that case.
  void _restoreFocusAfterModal(FocusNode? previousFocus) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _resolving) return;
      if (ModalRoute.of(context)?.isCurrent == false) return;
      if (previousFocus?.context != null && previousFocus!.canRequestFocus) {
        previousFocus.requestFocus();
        return;
      }
      if (_tab == ContentKind.live) {
        _focus.focusChannels();
      } else if (_visibleMedia(_tab).isNotEmpty) {
        _media(_tab).firstFocusNode.requestFocus();
      } else {
        _focusTabs();
      }
    });
  }

  void _setQuery(String value) {
    setState(() {
      _query = value;
      if (_tab != ContentKind.live) _clearMediaJumpTarget(_tab);
    });
    _searchTimer?.cancel();
    if (_tab == ContentKind.live) {
      // A new result set starts at the top — otherwise the cursor would keep an
      // index that now points at an unrelated channel.
      _focus.resetChannelSelection();
      _focus.clampSelection();
      return;
    }
    final controller = _media(_tab);
    final query = value.trim();
    if (query.length < 2) {
      controller.clearSearch();
      return;
    }
    _searchTimer = Timer(
      const Duration(milliseconds: 450),
      () => controller.search(query),
    );
  }

  /// Category ids not visible for [kind]: the user's explicit hidden set, plus
  /// any current category outside the allowlist.
  ///
  /// The second half is what hides a category the provider added **after** the
  /// user hid something. `hiddenCategoryIds` alone could never name a new id;
  /// `visibleCategoryIds` records what was visible when hiding was configured,
  /// and a new category is not in it.
  Set<String> _hiddenCategories(ContentKind kind) => effectiveHiddenCategoryIds(
    hidden: _config.hiddenCategoryIds(kind),
    visible: _config.visibleCategoryIds(kind),
    currentIds: switch (kind) {
      ContentKind.live => _live.categories.map((c) => c.id),
      _ =>
        (_media(kind).snapshot?.categories ?? const <MediaCategory>[])
            .map((c) => c.id),
    },
  );

  /// Gives a pre-allowlist hidden-category configuration its allowlist.
  ///
  /// Before the allowlist existed, a provider category added after the user
  /// hid categories was simply absent from the hidden set and therefore
  /// visible. On the first loaded catalog, record the categories visible
  /// **now** as the allowlist; every category added after that is outside it
  /// and stays hidden. (A category already synced by the time this runs is in
  /// that snapshot; hiding it once adds it to the hidden set.) Runs per kind
  /// because Live and Movies/Series load independently, and only writes when
  /// it actually migrates something.
  Future<void> _migrateCategoryAllowlists() async {
    var next = _config;
    var changed = false;
    for (final kind in const [
      ContentKind.live,
      ContentKind.movie,
      ContentKind.series,
    ]) {
      if (_allowlistMigratedKinds.contains(kind)) continue;
      final hidden = next.hiddenCategoryIds(kind);
      if (hidden.isEmpty || next.visibleCategoryIds(kind) != null) {
        _allowlistMigratedKinds.add(kind);
        continue;
      }
      final ids = switch (kind) {
        ContentKind.live => _live.categories.map((c) => c.id).toList(),
        _ =>
          (_media(kind).snapshot?.categories ?? const <MediaCategory>[])
              .map((c) => c.id)
              .toList(),
      };
      if (ids.isEmpty) continue;
      next = next.withCategoryVisibility(
        kind,
        hidden: hidden,
        visible: categoryAllowlistFor(hidden: hidden, currentIds: ids),
      );
      _allowlistMigratedKinds.add(kind);
      changed = true;
    }
    if (!changed || !mounted) return;
    setState(() => _config = next);
    await widget.store.save(next);
  }

  Set<String> _favoriteIds(ContentKind kind) => _favorites.ids(kind);

  bool _isFavorite(ContentKind kind, String id) =>
      _favorites.isFavorite(kind, id);

  Future<void> _loadFavorites(ContentKind kind) => _favorites.load(kind);

  /// Set an absolute favorite state (used by the fullscreen player's overlay
  /// star, which reports the desired final state rather than a toggle). Reuses
  /// [_toggleFavorite] so the empty-Favorites-view fallback still applies.
  Future<void> _setLiveFavorite(String id, bool favorite) async {
    if (_isFavorite(ContentKind.live, id) == favorite) return;
    await _toggleFavorite(ContentKind.live, id);
  }

  /// Unfavorite (or re-favorite) a channel belonging to a source other than the
  /// active one, from the player's star.
  ///
  /// Writes straight to the cache: [FavoritesController] holds only the active
  /// source's ids, so routing this through it would toggle the wrong source's
  /// favorite — or, where the ids happen to collide, the wrong channel.
  Future<void> _setForeignFavorite(
    String sourceId,
    String channelId,
    bool favorite,
  ) async {
    await widget.repo.db.setFavorite(
      sourceId,
      ContentKind.live,
      channelId,
      favorite,
    );
    if (!mounted) return;
    if (favorite) {
      // Re-favorited from the player: re-read so the row comes back in order.
      await _globalFavorites.load();
    } else {
      _globalFavorites.removeLocally(sourceId, channelId);
    }
    if (mounted) _ensureCrossSourceCategoryStillOffered();
    if (mounted) _focus.clampSelection();
  }

  /// Flips a foreign channel's favorite state, in whichever direction it is
  /// currently in. Used where the control is a true toggle (the phone preview
  /// sheet) rather than the cross-source list's remove-only star.
  Future<void> _toggleForeignFavorite(String sourceId, String channelId) async {
    final favorited = _globalFavorites.items.any(
      (item) => item.sourceId == sourceId && item.channel.id == channelId,
    );
    await _setForeignFavorite(sourceId, channelId, !favorited);
  }

  /// Star pressed on a row of the cross-source view.
  ///
  /// Every row there *is* a favorite, so the only meaningful action is removing
  /// it — and it has to be removed from the source that owns it. Matching the
  /// id against the visible rows keeps this correct when the same provider
  /// channel id exists in several sources.
  Future<void> _unfavoriteCrossSourceRow(String channelId) async {
    for (final item in _globalFavorites.items) {
      if (item.channel.id != channelId) continue;
      // A row from the *active* source goes through the normal path so the
      // per-source Favorites view's in-memory set stays in step; only a truly
      // foreign row needs the direct write.
      if (item.sourceId == widget.repo.source.id) {
        await _toggleFavorite(ContentKind.live, channelId);
      } else {
        await _setForeignFavorite(item.sourceId, channelId, false);
      }
      return;
    }
  }

  Future<void> _toggleFavorite(ContentKind kind, String id) async {
    final nowEmpty = await _favorites.toggle(kind, id);
    if (!mounted) return;
    if (kind == ContentKind.live) {
      // The cross-source view reads the same `favorites` table through its own
      // controller, which this write goes nowhere near — so without this it only
      // caught up on the next full reload, and a channel starred from the
      // ordinary list simply wasn't in "Favorites · All sources" until the user
      // refreshed, while the per-source Favorites view updated instantly.
      //
      // Incremental (see `applyLocalChange`), because this is a star press: a
      // full reload would re-read the OS keychain and requery every contributing
      // source on every one.
      final channel = _channelsById[id];
      if (channel != null) {
        unawaited(
          _globalFavorites.applyLocalChange(
            config: widget.config,
            channel: channel,
            favorite: _isFavorite(ContentKind.live, id),
          ),
        );
      }
      _focus.clampSelection();
    }
    if (!nowEmpty) return;
    // Emptying the Favorites view leaves nothing to select — fall back to All.
    var leftFavorites = false;
    setState(() {
      if (kind == ContentKind.live && _categoryId == kFavoritesCategoryId) {
        _categoryId = null;
        leftFavorites = true;
      } else if (kind != ContentKind.live) {
        _media(kind).resetFavoritesCategoryToAll();
      }
    });
    // The stored category is this fallback too, or the next launch would
    // restore a Favorites view with nothing in it.
    if (leftFavorites) unawaited(_rememberLiveCategory(null));
  }

  /// True when the cross-source view has something the per-source one doesn't.
  /// Also decides whether its category entry is offered at all.
  bool get _hasForeignFavorites => _globalFavorites.items.any(
    (item) => item.sourceId != widget.repo.source.id,
  );

  /// Falls back to "All" when the cross-source view is selected but no longer
  /// offered — unfavoriting the last foreign favorite, or switching to a source
  /// where every remaining favorite is local.
  ///
  /// Same reason the per-source Favorites view has this: the entry vanishes
  /// from the pane while `_categoryId` still points at it, leaving an empty
  /// list selected on a category the user cannot see or move off.
  void _ensureCrossSourceCategoryStillOffered() {
    if (!shouldLeaveCrossSourceFavoritesView(
      categoryId: _categoryId,
      hasForeignFavorites: _hasForeignFavorites,
    )) {
      return;
    }
    setState(() => _categoryId = null);
    _focus.resetChannelSelection();
    _focus.clampSelection();
    // Same record: the entry vanished, so "All channels" is where the next
    // launch has to land as well.
    unawaited(_rememberLiveCategory(null));
    // Leaving the cross-source view also changes the row extent (those rows
    // carry no EPG, so they run on the shorter one — `liveRowsShowEpg`), which
    // makes the retained pixel offset mean a different row than it did a frame
    // ago. Every other category switch resets the cursor and the scroll for the
    // same reason; this fallback is a category switch too, just one the user
    // didn't press.
    _scrollToTop();
  }

  /// Live categories shown in the pane/dropdown: the Favorites entry (only when
  /// something is favorited) followed by the enabled provider categories.
  List<Category> get _liveCategoriesForUi {
    final cats = _visibleCategories;
    final hasOwn = _favoriteIds(ContentKind.live).isNotEmpty;
    // "All sources" only earns a row when it would actually show something the
    // per-source view doesn't: favorites living in a *different* source. With
    // one source configured (or favorites in only this one) the two lists are
    // identical, and a duplicate entry is just noise on a remote.
    final hasForeign = _hasForeignFavorites;
    if (!hasOwn && !hasForeign) return cats;
    final l10n = _l10n;
    return [
      if (hasOwn)
        Category(id: kFavoritesCategoryId, title: l10n.categoriesFavorites),
      if (hasForeign)
        Category(
          id: kAllSourcesFavoritesCategoryId,
          title: l10n.categoriesFavoritesAllSources,
        ),
      ...cats,
    ];
  }

  List<MediaCategory> _mediaCategoriesForUi(ContentKind kind) {
    final cats = _visibleMediaCategories(kind);
    if (_favoriteIds(kind).isEmpty) return cats;
    return [
      MediaCategory(
        id: kFavoritesCategoryId,
        title: _l10n.categoriesFavorites,
        kind: kind,
      ),
      ...cats,
    ];
  }

  /// Live categories with disabled ones removed (for the pane/dropdown).
  List<Category> get _visibleCategories {
    final hidden = _hiddenCategories(ContentKind.live);
    if (hidden.isEmpty) return _live.categories;
    return _live.categories.where((c) => !hidden.contains(c.id)).toList();
  }

  /// Media categories for [kind] with disabled ones removed.
  List<MediaCategory> _visibleMediaCategories(ContentKind kind) {
    final all = _media(kind).snapshot?.categories ?? const <MediaCategory>[];
    final hidden = _hiddenCategories(kind);
    if (hidden.isEmpty) return all;
    return all.where((c) => !hidden.contains(c.id)).toList();
  }

  // Memoized filtered channel list. [_visible] is read from the build path
  // *and* every D-pad key event (move-down, focus restore, prune), so on a
  // large playlist an unmemoized O(N) filter would run several times per key
  // repeat. The key fields compare by identity (List/Set/SourceConfig don't
  // override ==): the controllers reassign fresh collections on change, and
  // the config is a fresh object per reload.
  List<Channel>? _visibleCache;
  (
    String?,
    String, // sorted multi-select ids, so a set change changes the key
    String,
    List<Channel>,
    Set<String>,
    SourceConfig,
    List<GlobalFavoriteChannel>, // cross-source rows, reassigned on change
  )?
  _visibleKey;

  // Preview and last-played resolution look channels up by id on every body
  // rebuild — which is every D-pad press — and they search the *unfiltered*
  // catalogue, so an unmemoized scan is O(N) per keypress on a large portal.
  // Keyed on the channel list's identity, like _visibleCache above: the
  // controller reassigns a fresh list on change.
  Map<String, Channel>? _channelsByIdCache;
  List<Channel>? _channelsByIdKey;

  Map<String, Channel> get _channelsById {
    final channels = _live.channels;
    if (identical(_channelsByIdKey, channels)) return _channelsByIdCache!;
    _channelsByIdKey = channels;
    return _channelsByIdCache = {for (final c in channels) c.id: c};
  }

  List<Channel> get _visible {
    final key = (
      _categoryId,
      (_liveFilterIds.toList()..sort()).join(_kLiveCategorySeparator),
      _query.trim().toLowerCase(),
      _live.channels,
      _favoriteIds(ContentKind.live),
      widget.config,
      _globalFavorites.items,
    );
    if (_visibleKey == key) return _visibleCache!;
    _visibleKey = key;
    return _visibleCache = _computeVisible();
  }

  /// The channels a typed number resolves against: **every** channel of the
  /// browsing context, with the category filter, the hidden categories and the
  /// search query all deliberately ignored.
  ///
  /// A number is a jump, not a search, and the user is explicit that a number
  /// reaches the whole list: matching against `_visible` would make the same
  /// digits resolve to different channels depending on which group (or search
  /// text) happened to be active, and would put every channel outside the
  /// current group out of reach of the keyboard entirely.
  ///
  /// So the space is **every channel some view can draw**, which is the union of
  /// the groups: the catalog minus the categories the user has disabled, plus
  /// the favorites — a favorite is shown from a disabled category on purpose, so
  /// it is reachable and therefore matchable. A channel no view can draw is
  /// deliberately *not* in the space: the chip would name it as the destination
  /// and then select nothing, and re-enabling a category the user turned off in
  /// source settings is not something a keystroke may do.
  ///
  /// The cross-source Favorites view is the one context where "all channels"
  /// means something other than the active source's catalog — its rows *are* the
  /// cache read across sources — so it answers with those rows rather than with
  /// the active source's channels, which it does not draw.
  List<Channel> get _numberSearchSpace {
    if (_categoryId == kAllSourcesFavoritesCategoryId) {
      return [for (final item in _globalFavorites.items) item.channel];
    }
    final hidden = _hiddenCategories(ContentKind.live);
    final favs = _favoriteIds(ContentKind.live);
    final space = <Channel>[];
    final seen = <String>{};
    for (final channel in _live.channels) {
      if (!seen.add(channel.id)) continue;
      if (!favs.contains(channel.id) && hidden.contains(channel.categoryId)) {
        continue;
      }
      space.add(channel);
    }
    return space;
  }

  List<Channel> _computeVisible() {
    final q = _query.trim().toLowerCase();
    // The cross-source view is not a filter over the loaded catalog — its rows
    // come from the cache across every source, so it replaces the list rather
    // than narrowing it. Category hiding is per-source and deliberately not
    // applied: a favorite is an explicit pick, exactly as in the per-source
    // Favorites view.
    if (_categoryId == kAllSourcesFavoritesCategoryId) {
      return [
        for (final item in _globalFavorites.items)
          if (q.isEmpty || item.channel.name.toLowerCase().contains(q))
            item.channel,
      ];
    }
    final favoritesView = _categoryId == kFavoritesCategoryId;
    // Multi-select: the union of the chosen categories, hidden groups still
    // excluded. Checked before the favorites branch because a multi selection
    // is never combined with Favorites (tapping Favorites clears the set).
    if (_liveFilterIds.isNotEmpty) {
      final hidden = _hiddenCategories(ContentKind.live);
      return _live.channels.where((c) {
        if (!_liveFilterIds.contains(c.categoryId)) return false;
        if (hidden.contains(c.categoryId)) return false;
        if (q.isNotEmpty && !c.name.toLowerCase().contains(q)) return false;
        return true;
      }).toList();
    }
    final favs = favoritesView ? _favoriteIds(ContentKind.live) : null;
    final hidden = _hiddenCategories(ContentKind.live);
    final matched = _live.channels.where((c) {
      if (favoritesView) {
        // Favorites are explicit picks, shown even from a disabled category.
        if (!favs!.contains(c.id)) return false;
      } else {
        if (hidden.contains(c.categoryId)) return false;
        if (_categoryId != null && c.categoryId != _categoryId) return false;
      }
      if (q.isNotEmpty && !c.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    if (!favoritesView) return matched;
    // Favorites read in catalog order: category order first, then the channel
    // order inside it — which `matched` already carries, having been filtered
    // straight out of the catalog. Every other category view is a single
    // category, so only this one has any grouping to do. Ranked against the
    // *full* category list rather than the visible one, because a favorite is
    // deliberately still shown when its category is disabled.
    final categoryRanks = catalogRanks(_live.categories.map((c) => c.id));
    return orderedByCatalog(
      matched,
      categoryRank: (c) => rankOf(categoryRanks, c.categoryId),
    );
  }

  // Memoized filtered media list, for the same reason as [_visible]: it is read
  // from both `_statusText` and `_buildBody`, which each listen to
  // `_dataListenable`, so a single notification re-filtered and re-allocated it
  // twice. Metadata enrichment is the worst case — the media controller
  // notifies once per 20-item chunk, and every live/favorites notification used
  // to pay for it too. Key fields compare by identity (MediaLibrarySnapshot,
  // List, Set and SourceConfig don't override ==) and the controller reassigns
  // fresh collections on every mutation (`_replaceItems` copies the snapshot and
  // the search results), so a stale hit is impossible.
  /// How many *screens* of a VOD tab's grid/list are revealed, per kind. The
  /// catalogue is loaded whole (global release-date sorting needs it), so paging
  /// is a display window over the already-loaded list — see
  /// [MediaTabView.displayPages], which computes the screenful size from the
  /// viewport. Reset to one on every dataset-replacing load, category change and
  /// sort change, so a new arrangement starts at the top.
  final Map<ContentKind, int> _mediaDisplayPages = {};

  /// Last automatic scroll-page request per tab. A scroll listener fires many
  /// times per gesture; without a small cooldown one flick would reveal several
  /// windows at once.
  final Map<ContentKind, int> _mediaAutoLoadAt = {};

  /// A load scheduled for the end of this frame. Scroll listeners fire during
  /// layout; calling `setState` there threw "setState during build" and showed
  /// Flutter's red error box while switching from Live to Movies.
  final Set<ContentKind> _mediaAutoLoadScheduled = {};

  final Map<ContentKind, FocusNode> _mediaJumpFocus = {};
  final Map<ContentKind, String> _mediaJumpTargets = {};
  final Map<ContentKind, int> _mediaJumpTargetIndexes = {};

  FocusNode _mediaJumpFocusFor(ContentKind kind) => _mediaJumpFocus.putIfAbsent(
    kind,
    () => RoutedFocusNode('media.${kind.name}.jump'),
  );

  void _clearMediaJumpTarget(ContentKind kind) {
    _mediaJumpTargets.remove(kind);
    _mediaJumpTargetIndexes.remove(kind);
  }

  List<MediaItem>? _visibleMediaCache;
  (
    ContentKind,
    MediaTabController,
    String?, // controller.categoryId
    MediaSort, // controller.sort
    String, // trimmed query (the lowercased form is derived from it)
    String?, // controller.searchQuery
    MediaLibrarySnapshot?,
    List<MediaItem>, // controller.searchResults
    Set<String>, // favorites for this kind
    SourceConfig, // hidden categories
    bool, // controller.hideWatched
    Map<String, double>, // controller.resumeProgress
  )?
  _visibleMediaKey;

  List<MediaItem> _visibleMedia(ContentKind kind) {
    final controller = _media(kind);
    final key = (
      kind,
      controller,
      controller.categoryId,
      controller.sort,
      _query.trim(),
      controller.searchQuery,
      controller.snapshot,
      controller.searchResults,
      _favoriteIds(kind),
      widget.config,
      controller.hideWatched,
      controller.resumeProgress,
    );
    if (_visibleMediaKey == key) return _visibleMediaCache!;
    _visibleMediaKey = key;
    return _visibleMediaCache = _computeVisibleMedia(kind);
  }

  List<MediaItem> _computeVisibleMedia(ContentKind kind) {
    final controller = _media(kind);
    final q = _query.trim().toLowerCase();
    final favoritesView = controller.categoryId == kFavoritesCategoryId;
    final favs = favoritesView ? _favoriteIds(kind) : null;
    final hidden = _hiddenCategories(kind);
    List<MediaItem> withoutWatched(List<MediaItem> items) =>
        controller.hideWatched
        ? mediaWithoutWatched(items, controller.resumeProgress)
        : items;
    if (q.length >= 2 && controller.searchQuery == _query.trim()) {
      final results = controller.searchResults;
      // Sorted like the catalogue: a search is the same grid with a filter on
      // it, and a relevance-ordered result set that reshuffles when the user
      // picks a sort would be answering two questions at once.
      return sortedMedia(
        withoutWatched(
          results.where((item) {
            if (favoritesView) return favs!.contains(item.id);
            return !hidden.contains(item.categoryId);
          }).toList(),
        ),
        controller.sort,
      );
    }
    final items = controller.snapshot?.items ?? const <MediaItem>[];
    final matched = items.where((item) {
      if (favoritesView) {
        if (!favs!.contains(item.id)) return false;
      } else {
        if (hidden.contains(item.categoryId)) return false;
      }
      if (q.isNotEmpty && !item.title.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    if (!favoritesView) {
      return sortedMedia(withoutWatched(matched), controller.sort);
    }
    // Same rule as the live Favorites view — see `_computeVisible`.
    final categoryRanks = catalogRanks(
      (controller.snapshot?.categories ?? const <MediaCategory>[]).map(
        (c) => c.id,
      ),
    );
    // Catalog order first, so it is the tie-break the sort falls back to: a
    // Favorites row whose title ties, or that has no release date, keeps the
    // reading order the user already agreed to.
    return sortedMedia(
      withoutWatched(
        orderedByCatalog(
          matched,
          categoryRank: (item) => rankOf(categoryRanks, item.categoryId),
        ),
      ),
      controller.sort,
    );
  }

  /// The cross-source favorite backing [channel], or null when this isn't the
  /// "All sources" view.
  ///
  /// Matched by **identity**, not by id: the same provider channel id can exist
  /// in several sources — the duplicate case this whole view has to handle —
  /// and the visible list holds the controller's own [Channel] instances, so
  /// identity is exact where an id would be ambiguous.
  /// Lookup tables for [_crossSourceFavoriteFor], rebuilt only when the
  /// controller republishes its list.
  ///
  /// That resolver runs for **every visible row on every rebuild** — now twice
  /// per row, once for the source chip and once for the guide — and the live
  /// list rebuilds on every D-pad press. Two linear scans of the whole
  /// favorites list per call is precisely the shape that makes a remote feel
  /// unresponsive, so it is a pair of maps instead. Keyed on the list's
  /// identity, like [_channelsById]: the controller assigns a fresh list on
  /// every change.
  ({
    Map<Channel, GlobalFavoriteChannel> byInstance,
    Map<String, GlobalFavoriteChannel> byId,
  })?
  _crossSourceIndexCache;
  List<GlobalFavoriteChannel>? _crossSourceIndexKey;

  ({
    Map<Channel, GlobalFavoriteChannel> byInstance,
    Map<String, GlobalFavoriteChannel> byId,
  })
  get _crossSourceIndex {
    final items = _globalFavorites.items;
    if (identical(_crossSourceIndexKey, items)) return _crossSourceIndexCache!;
    _crossSourceIndexKey = items;
    // Explicitly identity-keyed: `Channel` has no `==` override today, and this
    // must not silently become a value lookup if one is ever added — the whole
    // point of the first probe is that it beats an ambiguous id.
    final byInstance = Map<Channel, GlobalFavoriteChannel>.identity();
    final byId = <String, GlobalFavoriteChannel>{};
    for (final item in items) {
      byInstance[item.channel] = item;
      // First match wins, as the scan it replaces did.
      byId.putIfAbsent(item.channel.id, () => item);
    }
    return _crossSourceIndexCache = (byInstance: byInstance, byId: byId);
  }

  GlobalFavoriteChannel? _crossSourceFavoriteFor(Channel channel) {
    if (_categoryId != kAllSourcesFavoritesCategoryId) return null;
    final index = _crossSourceIndex;
    // Identity first — exact even when two sources carry the same channel id,
    // which is the duplicate case this view exists to disambiguate.
    //
    // Then by id. `load()` republishes fresh `Channel` instances (a re-favorite
    // from the player, a `_loadLive` refresh), so a reload between the frame
    // that built the row and this callback running would miss on identity
    // alone — and falling through would play a *foreign* channel through the
    // active source's repository. Ambiguous only when the same id exists in
    // several sources and the instance is stale, which is strictly better than
    // resolving against the wrong provider outright.
    return index.byInstance[channel] ?? index.byId[channel.id];
  }

  /// Now/next for [channel], resolved through whichever source owns it.
  ///
  /// A [foreign] row's guide lives under **its own** source id. Reading the
  /// active source's maps by channel id would show a *different* provider's
  /// programme against this channel, because provider ids are unique only
  /// within a provider — which is exactly the collision this view puts two of
  /// in one list.
  ///
  /// Every surface that prints a programme goes through here: the row, the
  /// preview panel, the phone preview sheet and the fullscreen player. They
  /// used to hand a foreign row `null` on all four, so a cross-source favorite
  /// showed no guide anywhere.
  ({Programme? now, Programme? next}) _epgFor(
    Channel channel, {
    required bool foreign,
    required String sourceId,
  }) => foreign
      ? _globalFavorites.epgFor(sourceId, channel.id)
      : (now: _live.now[channel.id], next: _live.next[channel.id]);

  /// Now/next for a row of the cross-source Favorites view.
  ///
  /// Resolved through the row's **owning** source, which is the entire reason
  /// this view can carry a guide at all: the active source's maps are keyed by
  /// channel id, and a foreign row's id can mean a different channel there — so
  /// reading them would print that provider's programme against this one.
  ///
  /// A foreign source's guide is only refreshed while that source is active, so
  /// it can be stale. That degrades to *nothing* rather than to something
  /// wrong: both halves of the query are bounded by the current instant, so an
  /// out-of-date guide simply stops matching and the row draws plain.
  ({Programme? now, Programme? next}) _crossSourceEpgFor(Channel channel) {
    final item = _crossSourceFavoriteFor(channel);
    if (item == null) return (now: null, next: null);
    return _globalFavorites.epgFor(item.sourceId, item.channel.id);
  }

  // ── In-player live zapping ─────────────────────────────────────────────────

  /// The channels an in-player zap may walk — the *launch range*.
  ///
  /// It is deliberately the list the user was looking at, not the whole
  /// source: Up/Down in the player should mean the same thing Up/Down meant in
  /// the list they came from. Three shapes:
  ///
  /// - the **cross-source Favorites** view contributes its own rows, each with
  ///   the `SourceConfig` that owns it — zapping across providers is the one
  ///   case where consecutive entries resolve through different repositories;
  /// - a **search** has no meaningful neighbours ("the next result" is not a
  ///   next channel), so it falls back to the whole active source, minus the
  ///   categories the user disabled;
  /// - otherwise the visible category, in catalog order.
  ///
  /// [explicit] overrides all of it — the EPG grid hands over the list it is
  /// showing, which is what its Up/Down already walks.
  ({List<ZapEntry> entries, int index, String categoryId, String label})
  _zapRangeFor(
    Channel channel, {
    List<Channel>? explicit,
    String? explicitCategoryId,
    String? explicitLabel,
  }) {
    if (explicit == null && _categoryId == kAllSourcesFavoritesCategoryId) {
      final items = _globalFavorites.items;
      var index = items.indexWhere((item) => identical(item.channel, channel));
      if (index < 0) {
        index = items.indexWhere((item) => item.channel.id == channel.id);
      }
      if (index >= 0) {
        return (
          entries: [
            for (final item in items)
              ZapEntry(
                channel: item.channel,
                config: item.config,
                sourceName: item.sourceLabel,
              ),
          ],
          index: index,
          categoryId: '',
          label: _l10n.categoriesFavoritesAllSources,
        );
      }
    }
    final channels =
        explicit ??
        (_query.trim().isEmpty ? _visible : _unhiddenLiveChannels());
    // Indexed over the *channels*, before they are wrapped: the wrapper is
    // lazy precisely so an unfiltered 250k-channel range costs nothing, and
    // scanning wrapped entries would throw that away.
    var index = channels.indexWhere((c) => identical(c, channel));
    if (index < 0) index = channels.indexWhere((c) => c.id == channel.id);
    if (index < 0) {
      // Not in the range after all (a hidden category reached through search,
      // a list that moved under us). A one-entry range makes zapping an
      // honest no-op rather than walking a list this channel isn't in.
      return (
        entries: zapEntriesOf(
          [channel],
          config: _configForChannel(channel),
          sourceName: widget.repo.source.name,
        ),
        index: 0,
        categoryId: '',
        label: channel.name,
      );
    }
    // The quick list's channels-mode heading, and the category its own
    // categories mode opens pre-selected on. A search fallback is "everything"
    // as far as re-ranging goes — it is not a category the provider knows
    // about. An **explicit** range (the EPG grid) carries the list's own
    // category back with it: the grid is filtered by the same category, so the
    // quick list opening on "All channels" there was simply wrong.
    final ranged = explicit == null && _query.trim().isEmpty;
    final String categoryId;
    final String label;
    if (explicit != null) {
      categoryId = explicitCategoryId ?? '';
      label = explicitLabel ?? _categoryTitleFor(categoryId);
    } else if (ranged) {
      // A union carries its own id rather than "no category": `''` is the
      // mode's "everything" row, and the quick list's categories rung
      // highlights what this id names —
      final identity = _liveRangeIdentity;
      categoryId = identity.id;
      label = identity.label;
    } else {
      categoryId = '';
      label = _categoryTitleFor(categoryId);
    }
    return (
      entries: zapEntriesOf(
        channels,
        config: widget.config,
        sourceName: widget.repo.source.name,
      ),
      index: index,
      categoryId: categoryId,
      label: label,
    );
  }

  /// The live view's own range id and heading: what the player's quick list
  /// prints in its channels mode and pre-selects in its categories mode.
  ///
  /// One source of truth for the list, the zap controller and the EPG handover.
  /// A union gets its own `multi:` id — `''` would highlight **All channels**
  /// and leave no row for the categories the session is walking.
  ({String id, String label}) get _liveRangeIdentity {
    if (_categoryId == kAllSourcesFavoritesCategoryId) {
      return (id: '', label: _l10n.categoriesFavoritesAllSources);
    }
    final union = _liveFilterIds.length >= 2;
    final id = union
        ? multiLiveCategoryId(_liveFilterIds)
        : (_categoryId ?? '');
    return (
      id: id,
      label: union ? _multiCategoryTitle() : _categoryTitleFor(id),
    );
  }

  /// "Sports + News" (or "Sports + 2 more") for a multi-select range's banner.
  String _multiCategoryTitle() {
    final titles = [
      for (final category in _liveCategoriesForUi)
        if (_liveFilterIds.contains(category.id)) category.title,
    ];
    if (titles.length <= 2) return titles.join(' + ');
    return _l10n.categoriesMultiMore(titles.first, titles.length - 1);
  }

  /// Display title for a live category id, `''` meaning "All channels" — the
  /// same wording the sidebar's first row uses.
  String _categoryTitleFor(String categoryId) {
    if (categoryId.isEmpty) return _l10n.categoriesAllChannels;
    if (categoryId.startsWith(kMultiLiveCategoryPrefix)) {
      return _multiCategoryTitle();
    }
    for (final category in _liveCategoriesForUi) {
      if (category.id == categoryId) return category.title;
    }
    return _l10n.categoriesAllChannels;
  }

  /// The active source's channels in one category, in catalog order, with no
  /// search filter — what the quick list re-ranges a session to.
  ///
  /// Deliberately the same rules [_computeVisible] applies (hidden categories
  /// dropped, a Favorites view ranked by the catalog) minus the query, so a
  /// range picked in the player is the range the list would have shown.
  List<Channel> _liveChannelsForCategory(String? categoryId) {
    final favoritesView = categoryId == kFavoritesCategoryId;
    final favs = favoritesView ? _favoriteIds(ContentKind.live) : null;
    final hidden = _hiddenCategories(ContentKind.live);
    final matched = _live.channels
        .where((c) {
          if (favoritesView) return favs!.contains(c.id);
          if (hidden.contains(c.categoryId)) return false;
          if (categoryId != null && c.categoryId != categoryId) return false;
          return true;
        })
        .toList(growable: false);
    if (!favoritesView) return matched;
    final categoryRanks = catalogRanks(_live.categories.map((c) => c.id));
    return orderedByCatalog(
      matched,
      categoryRank: (c) => rankOf(categoryRanks, c.categoryId),
    );
  }

  /// The active source's channels minus the categories the user disabled —
  /// the search-launch zap range. Hidden categories are excluded because the
  /// user turned them off; a search *result* from one is still playable, it
  /// just isn't somewhere Up/Down should wander into.
  List<Channel> _unhiddenLiveChannels() {
    final hidden = _hiddenCategories(ContentKind.live);
    if (hidden.isEmpty) return _live.channels;
    return _live.channels
        .where((c) => !hidden.contains(c.categoryId))
        .toList(growable: false);
  }

  /// Builds the zap controller for one fullscreen session. Live only — VOD and
  /// catch-up have no channel neighbours. Reads the random-zapping preference
  /// fresh on every open: a value the user just toggled in Settings (a route
  /// pushed over this screen) would otherwise be missed by a value cached at
  /// screen init.
  Future<LiveZapController> _zapControllerFor(
    Channel channel, {
    List<Channel>? explicit,
    String? explicitCategoryId,
    String? explicitLabel,
  }) async {
    final range = _zapRangeFor(
      channel,
      explicit: explicit,
      explicitCategoryId: explicitCategoryId,
      explicitLabel: explicitLabel,
    );
    final random = await const AppSettingsStore().randomZapping();
    // A handset scrolls the in-player channel list with a finger, so it gets
    // the whole range; a TV/desktop surface walks the cursor and keeps the
    // 40-row window (`LiveZapController.windowRows`). The cap only guards
    // against a pathological category — a real touch scroll never needs more
    // than a few thousand rows in one payload.
    final touchList = (Platform.isAndroid && !isTelevision) || Platform.isIOS;
    final windowRows = touchList
        ? math.min(range.entries.length, 4000)
        : kZapWindowRows;
    return LiveZapController(
        entries: range.entries,
        initialIndex: range.index,
        rangeCategoryId: range.categoryId,
        rangeLabel: range.label,
        l10n: _l10n,
        recall: _zapRecall,
        catalog: _ChannelListZapCatalog(this),
        random: random,
      )
      ..windowRows = windowRows
      ..onChannelChanged = (entry) {
        // Keeps the toolbar's "last channel" target and the post-playback
        // selection restore pointed at the channel the session is really on.
        // The record is keyed by (sourceId, channelId) and a zap can cross
        // sources from the cross-source Favorites view, so this is the *entry's*
        // owning source — never the active one.
        if (mounted) {
          _notePlayedChannel(entry.channelId, sourceId: entry.sourceId);
        }
      }
      ..onRandomChanged = (value) {
        unawaited(const AppSettingsStore().setRandomZapping(value));
      };
  }

  /// A session the quick list re-ranged ends on a channel from the range it
  /// was re-ranged *to*, which the list it launched from may not contain —
  /// restoring selection there fell back to the first row. Follow the session
  /// into its category so the row it ended on is the one selected.
  ///
  /// Only an active-source category is followed. The cross-source Favorites
  /// range re-ranges by *owning source*, which is not a category this list
  /// has; every row of those sub-ranges is still in the view it launched from.
  void _followZapRange(LiveZapController zap) {
    if (!zap.zapped || !zap.reRanged) return;
    if (_tab != ContentKind.live) return;
    if (_categoryId == kAllSourcesFavoritesCategoryId) return;
    final id = zap.rangeCategoryId;
    if (id.startsWith(_kZapSourcePrefix)) return;
    final categoryId = id.isEmpty ? null : id;
    if (categoryId == _categoryId) return;
    setState(() => _categoryId = categoryId);
    _focus.syncCategorySelection(categoryId);
  }

  Future<void> _play(Channel channel) async {
    if (_resolving) return;
    final isWide = isWideLayout(MediaQuery.sizeOf(context));
    // A cross-source favorite plays through *its own* source's repository, on
    // every path below — the preview, the resolve, the fullscreen route and
    // that route's reconnect re-resolve. Resolving it against the active
    // source would hand provider A a channel id that means something else
    // there (or nothing), and spend a single-use create_link doing it.
    final playRepo = _repoForChannel(channel);
    if (!isWide) {
      await _openFullscreenDirect(channel, playRepo);
      return;
    }

    // On wide screens, reconcile with whatever this channel's preview is doing.
    switch (decideChannelPlayAction(
      sameChannelPreview: _isPreviewing(channel),
      previewHasStream: _preview.stream != null,
      previewLoading: _preview.loading,
    )) {
      case ChannelPlayAction.openFullscreen:
        await _openLivePlayer(channel, _preview.stream!, repo: playRepo);
      case ChannelPlayAction.awaitPreviewThenOpen:
        await _openLivePlayerWhenPreviewReady(channel, repo: playRepo);
      case ChannelPlayAction.startPreview:
        // First OK starts the preview — silently, like every other preview.
        // "Deliberate" says the user asked for a *picture*, not for sound; a
        // TV that starts talking because a channel was merely previewed is the
        // complaint this answers. The preview panel's mute button unmutes.
        await _preview.start(
          channel,
          muted: true,
          from: playRepo,
          bufferPreset: _bufferPresetForChannel(channel),
          aspectLabel: _aspectLabelFor(_configForChannel(channel), channel.id),
        );
    }
  }

  /// Resolve and open fullscreen with no preview involved, through [repo] —
  /// the active source's on a narrow screen, or the owning source's for a
  /// cross-source favorite.
  Future<void> _openFullscreenDirect(
    Channel channel,
    LibraryRepository repo,
  ) async {
    // A repository other than the active one means a cross-source favorite:
    // its EPG and favorite state live under its own source id, not the active
    // controllers' (which only ever hold the active source).
    final foreign = !identical(repo, widget.repo);
    // **Silence any running preview first.** This body used to be the
    // narrow-screen path only, where no preview exists — it is now also the
    // cross-source path on wide screens, where one may well be playing. A
    // non-adopted fullscreen that leaves the preview running doubles the audio
    // and holds a second provider connection open (CLAUDE.md, "any *non*-adopted
    // fullscreen must silence the running preview"). Stopped, not paused: the
    // channel is by definition a different one, so its connection must go.
    if (_preview.channelId != null || _preview.nativeActive) {
      await _preview.stop();
    }
    {
      setState(() => _resolving = true);
      // Zapping is not a wide-layout privilege: a phone with a keyboard, and
      // any set-top box that fell to the narrow layout, reach this path too.
      final zap = await _zapControllerFor(channel);
      ({ZapEntry entry, Programme programme})? pendingCatchup;
      var opened = false;
      try {
        DiagnosticsLog.instance.add(
          'library',
          'open live fullscreen source=${repo.source.name} channel=${channel.name} id=${channel.id}',
        );
        final stream = await repo.resolve(channel);
        if (!mounted) return;
        _notePlayedChannel(channel.id, sourceId: repo.source.id);
        opened = true;
        final epg = _epgFor(
          channel,
          foreign: foreign,
          sourceId: repo.source.id,
        );
        await Navigator.of(context).push(
          PageRouteBuilder(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => PlayerScreen(
              title: _channelTitleLabel(channel, null),
              stream: stream,
              sourceName: repo.source.name,
              zap: zap,
              bufferPreset: _bufferPresetForChannel(channel),
              initialAspectLabel: _aspectLabelFor(
                _configForChannel(channel),
                channel.id,
              ),
              initialAspectPinned: _aspectPinnedFor(
                _configForChannel(channel),
                channel.id,
              ),
              onAspectChanged: _persistGlobalAspect,
              onAspectPinned: (label, _) => _persistAspectPin(
                _configForChannel(channel),
                channel.id,
                label,
              ),
              epgNow: epg.now,
              epgNext: epg.next,
              favoriteInitial: foreign
                  ? true
                  : _isFavorite(ContentKind.live, channel.id),
              onSetFavorite: (fav) => foreign
                  ? _setForeignFavorite(repo.source.id, channel.id, fav)
                  : _setLiveFavorite(channel.id, fav),
              // Live reloads (reconnect watchdog, "Go to live") re-resolve
              // through the source: Stalker create_link tokens are
              // single-use, so the originally resolved URL is dead after any
              // portal-side kill.
              resolveAgain: () => repo.resolve(channel),
              iosEngineKey: channel.id,
              preferWindowsEmbedded: Platform.isWindows,
            ),
          ),
        );
        _restoreListFocusAfterPlayback();
      } catch (e) {
        if (mounted) {
          _messenger.showSnackBar(
            SnackBar(
              content: Text(_l10n.playbackErrorPlay(redactText('$e'))),
            ),
          );
        }
      } finally {
        pendingCatchup = zap.pendingCatchup;
        if (opened) {
          _zapRecall = zap.recall;
          // Where the session ended, **if its quick list left the launch
          // range**: the tab has to come back to the group the user actually
          // watched. `reRanged` is the guard that keeps this inert for a session
          // that only zapped inside the group it opened from (and for the
          // cross-source view, whose launch range id is `''` like "All").
          _playedRange = zap.reRanged
              ? (id: zap.rangeCategoryId, label: zap.rangeLabel)
              : null;
        }
        zap.dispose();
        if (mounted) setState(() => _resolving = false);
      }
      await _runPendingZapRequest(pendingCatchup);
    }
  }

  /// Second OK on a channel whose preview is still resolving: wait for the
  /// resolve already in flight and then hand it to fullscreen, rather than
  /// starting a competing one (see [ChannelPlayAction.awaitPreviewThenOpen]).
  ///
  /// `_resolving` is held across the wait, which both shows the list's
  /// in-progress affordance and makes [_play]'s own re-entry guard swallow
  /// further presses — a remote user leaning on OK can't stack resolves.
  Future<void> _openLivePlayerWhenPreviewReady(
    Channel channel, {
    LibraryRepository? repo,
  }) async {
    setState(() => _resolving = true);
    try {
      await _preview.pendingStart;
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
    if (!mounted) return;
    // The wait can end in something other than "this channel is playing": the
    // resolve failed, or a newer `start` superseded it. Open only what actually
    // came up, and never restart anything from here — a failed preview shows
    // its own error and the next OK retries it.
    if (!_isPreviewing(channel) || _preview.stream == null) return;
    await _openLivePlayer(channel, _preview.stream!, repo: repo);
  }

  /// Opens fullscreen playback for [channel]/[stream]. When [reusePreview] and
  /// the preview is already showing this exact channel, the fullscreen player
  /// *adopts* the running preview engine instead of resolving/opening fresh:
  /// on Android the native Activity takes over the shared ExoPlayer engine
  /// (only the video surface moves — audio and buffer never stop); elsewhere
  /// the same media_kit [Player] is handed to [PlayerScreen]. On Linux that
  /// covers SDR and all of X11; only a **Wayland HDR** source instead takes
  /// the non-seamless native mpv path (it can't adopt anything — see
  /// [FullscreenHandoff.stopResolveFresh]). Seamless adoption leaves the
  /// preview playing, not paused, around the handoff.
  ///
  /// [resumePreviewOnReturn] is false for the phone sheet (no panel to return
  /// to): the preview is stopped once fullscreen exits instead of resumed.
  Future<void> _openLivePlayer(
    Channel channel,
    StreamInfo stream, {
    bool reusePreview = true,
    bool resumePreviewOnReturn = true,
    LibraryRepository? repo,
    List<Channel>? zapChannels,
    String? zapCategoryId,
    String? zapLabel,
  }) async {
    // The owning source: the active one for an ordinary channel, another
    // provider's for a cross-source favorite. Everything the route needs from
    // "the source" comes from here — name, re-resolve, reconnect — and the
    // things that live only under the *active* source (EPG, the favorites set)
    // are answered differently when they disagree.
    final playRepo = repo ?? widget.repo;
    final foreign = !identical(playRepo, widget.repo);
    setState(() => _resolving = true);
    final navigator = Navigator.of(context);
    final messenger = _messenger;
    var playbackStream = stream;
    // Set only while the Wayland+HDR stop-and-resolve-fresh path below has
    // torn the preview down but not yet completed the fullscreen push — if
    // resolve() or route setup throws in that window, the catch block
    // restarts the same preview so the pane doesn't sit dead until an
    // unrelated selection change.
    var restorePreviewOnFailure = false;
    // Assigned once `decision` is known (inside the try, after the await
    // below) — declared here so the catch block can still read it.
    var previewWasMuted = false;
    // The session's channel cursor. Owned here, not by the route: the route
    // reads through it while it is up, and the return leg below reads where
    // the session *ended* — which is not where it started as soon as the user
    // zaps.
    final zap = await _zapControllerFor(
      channel,
      explicit: zapChannels,
      explicitCategoryId: zapCategoryId,
      explicitLabel: zapLabel,
    );
    ({ZapEntry entry, Programme programme})? pendingCatchup;
    var opened = false;
    try {
      DiagnosticsLog.instance.add(
        'library',
        'open live fullscreen source=${playRepo.source.name} channel=${channel.name} id=${channel.id}',
      );
      _notePlayedChannel(channel.id, sourceId: playRepo.source.id);
      // Native discovery can require an external mpv version probe on its
      // first call. The result only matters for a same-channel HDR preview;
      // probing for SDR or a non-adoptable preview added avoidable latency to
      // ordinary opens after the Linux native path was introduced.
      final initialSameChannelPreview = _preview.isPreviewing(
        playRepo.source.id,
        channel.id,
      );
      final initialPreviewHasStream = _preview.stream != null;
      final initialStreamLikelyHdr = _preview.hasEmbeddedPlayer
          ? isHdrColorimetry(
              gamma: _preview.player.state.videoParams.gamma,
              primaries: _preview.player.state.videoParams.primaries,
              matrix: _preview.player.state.videoParams.colormatrix,
            )
          : false;
      final shouldProbeLinux = shouldProbeLinuxNativeForHandoff(
        isLinux: Platform.isLinux,
        reusePreview: reusePreview,
        sameChannelPreview: initialSameChannelPreview,
        previewHasStream: initialPreviewHasStream,
        streamLikelyHdr: initialStreamLikelyHdr,
      );
      final linuxNative =
          shouldProbeLinux && await LinuxNativeSession.nativeLikelyAvailable();
      // Preview state is read exactly once, here — after every await that
      // precedes the decision — and every downstream boolean is derived from
      // `decision` alone. A previous version recomputed an "adoptPreview"
      // local from preview state read *before* the await above while
      // `decision` read it after; a preview-state change mid-await (e.g. the
      // native engine reporting mid-flight that a channel is unsupported)
      // could desync the two, risking double audio or a second provider
      // connection. Reading once also fixed a latent bug: the old duplicate
      // formula ignored the isAndroid gate baked into `decideFullscreenHandoff`,
      // so an Android same-channel *fallback* preview (native engine not
      // active) — correctly decided as pausePreview — was nonetheless treated
      // as adoptable at the `existingPlayer`/restore-mute call sites below.
      final previewChannelId = _preview.channelId;
      // Read here with the rest of the preview state, not via
      // `_preview.isPreviewing` — the read-once discipline above is the whole
      // point of this block, and a helper that re-reads the controller would
      // reintroduce exactly the desync it exists to prevent.
      final previewSourceId = _preview.previewSourceId;
      final previewNativeActive = _preview.nativeActive;
      final previewStreamUrl = _preview.stream?.url;
      final previewHasStream = previewStreamUrl != null;
      final previewMuted = _preview.isMuted;
      final previewPlaying = previewChannelId != null || previewNativeActive;
      // "Same channel" means same *source* too: the identical id in another
      // provider's list is a different channel, and adopting its engine would
      // put provider A's stream behind provider B's title.
      final sameChannelPreview =
          previewChannelId == channel.id &&
          previewSourceId == playRepo.source.id;
      // Read the preview engine's current colorimetry: only a Wayland *HDR*
      // source justifies the native mpv path's non-seamless fresh-resolve cost
      // (SDR/X11 stay embedded/seamless). The embedded preview player carries
      // media_kit's videoParams; guard on hasEmbeddedPlayer so we never
      // lazily spin one up (and it's always false on Android's native preview).
      final streamLikelyHdr = _preview.hasEmbeddedPlayer
          ? isHdrColorimetry(
              gamma: _preview.player.state.videoParams.gamma,
              primaries: _preview.player.state.videoParams.primaries,
              matrix: _preview.player.state.videoParams.colormatrix,
            )
          : false;
      // iOS: the preview is always embedded media_kit/libmpv, but an
      // AVPlayer-routed channel goes fullscreen on a presented AVPlayerLayer
      // controller — a different engine, so nothing can be adopted. Cheap to
      // decide (a pure function of the already-resolved preview URL, no probe),
      // so it's computed inline with the rest of the once-only preview read.
      final crossEngine =
          Platform.isIOS &&
          previewStreamUrl != null &&
          selectIosEngine(
                url: previewStreamUrl,
                memoKey: channel.id,
                forcedMpv: IosEngineMemo.forcedMpv,
              ) ==
              IosPlaybackEngine.avPlayer;
      final decision = decideFullscreenHandoff(
        reusePreview: reusePreview,
        sameChannelPreview: sameChannelPreview,
        previewHasStream: previewHasStream,
        isAndroid: Platform.isAndroid,
        nativePreviewActive: previewNativeActive,
        linuxNativeLikely: linuxNative,
        previewPlaying: previewPlaying,
        streamLikelyHdr: streamLikelyHdr,
        crossEngineFullscreen: crossEngine,
      );
      final adoptNative = decision.adoptsNativePreview;
      // Covers both cross-engine shapes: Linux Wayland-HDR native mpv and iOS
      // AVPlayer. Only the Linux one sets `preferLinuxNative` below.
      final stopResolveFresh = decision.stopsAndResolvesFresh;
      // Same channel (a media_kit-fallback preview going native-fullscreen):
      // pause and resume on return. A *different* channel (the "last channel"
      // zap / EPG-grid play, which resolve fresh with reusePreview: false and so
      // never adopt the engine previewing whatever else): stop it outright — not
      // just pause — so we neither double the audio nor hold a second provider
      // connection open (single-connection accounts would refuse the new stream).
      final pausedPreview = decision.pausesPreview;
      final stoppedPreview = decision.stopsPreview;
      // Fullscreen always plays at full volume; used to restore a muted
      // (desktop auto-hover) preview once we return. True for every decision
      // that adopts the running engine (seamlessly or via the Wayland+HDR
      // stop-and-resolve-fresh path) — not for a merely paused/stopped one.
      previewWasMuted =
          (decision.seamless || decision.stopsAndResolvesFresh) && previewMuted;
      DiagnosticsLog.instance.add(
        'library',
        'preview return mute=$previewWasMuted decision=${decision.name}',
      );
      DiagnosticsLog.instance.add(
        'library',
        'fullscreen open decision=${decision.name} linuxNative=$linuxNative '
            'hdr=$streamLikelyHdr crossEngine=$crossEngine',
      );
      if (stoppedPreview) {
        await _preview.stop();
      } else if (pausedPreview) {
        await _preview.pause();
      } else if (stopResolveFresh) {
        // The incoming engine (Linux native mpv process / iOS AVPlayer) opens
        // its own provider connection — a merely-paused media_kit engine would
        // still hold its connection open (a single-connection portal then sees
        // two, fighting each other in a create_link storm), and the preview's
        // already-resolved stream carries a spent single-use Stalker
        // play_token — so stop outright and re-resolve fresh instead of
        // reusing `stream`.
        await _preview.stop();
        // If resolve() or the route setup below throws before the push goes
        // through, the catch block restarts this same preview — otherwise it
        // would sit dead (channelId set, stream null) until an unrelated
        // selection change.
        restorePreviewOnFailure = true;
        playbackStream = await playRepo.resolve(channel);
      }
      final epg = _epgFor(
        channel,
        foreign: foreign,
        sourceId: playRepo.source.id,
      );
      // Context-independent on purpose — nothing in the player derives from
      // the route builder's element.
      Widget buildPlayer() => PlayerScreen(
        title: _channelTitleLabel(channel, null),
        stream: playbackStream,
        sourceName: playRepo.source.name,
        // Live zapping: from here on the *controller* answers "which channel
        // is this?", including for the reconnect re-resolve, the favourite
        // star and the stored aspect mode. The fields around it stay as the
        // initial values.
        zap: zap,
        bufferPreset: _bufferPresetForChannel(channel),
        initialAspectLabel: _aspectLabelFor(
          _configForChannel(channel),
          channel.id,
        ),
        initialAspectPinned: _aspectPinnedFor(
          _configForChannel(channel),
          channel.id,
        ),
        onAspectChanged: _persistGlobalAspect,
        onAspectPinned: (label, _) =>
            _persistAspectPin(_configForChannel(channel), channel.id, label),
        epgNow: epg.now,
        epgNext: epg.next,
        existingPlayer: decision.adoptsEmbeddedPreview ? _preview.player : null,
        existingController: decision.adoptsEmbeddedPreview
            ? _preview.controller
            : null,
        adoptNativePreview: adoptNative,
        // Wayland+HDR: open straight to native mpv (the preview was stopped and
        // `playbackStream` re-resolved fresh above). SDR/X11 open embedded and
        // escalate to native later only if the source turns out to be HDR.
        // Explicitly Linux-gated: iOS reaches `stopResolveFresh` too (the
        // AVPlayer cross-engine case), and must not ask for a Linux mpv process.
        preferLinuxNative: Platform.isLinux && stopResolveFresh,
        // iOS: stable content id for the AVPlayer-failure memo, so a container
        // sniff that turns out wrong is remembered per channel.
        iosEngineKey: channel.id,
        // Windows: keep an adopted **SDR** preview on its embedded texture for a
        // seamless handoff both ways (no `vo` swap to the native HWND, preview
        // never disposed). HDR keeps the native HWND path for real D3D11 HDR —
        // the same SDR-embedded / HDR-dedicated split Linux uses.
        preferWindowsEmbedded:
            decision.adoptsEmbeddedPreview &&
            Platform.isWindows &&
            !streamLikelyHdr,
        // `FavoritesController` holds only the active source's ids, so a
        // foreign row's star has to be answered — and written — against its own
        // source. A cross-source row is by definition favorited.
        favoriteInitial: foreign
            ? true
            : _isFavorite(ContentKind.live, channel.id),
        onSetFavorite: (fav) => foreign
            ? _setForeignFavorite(playRepo.source.id, channel.id, fav)
            : _setLiveFavorite(channel.id, fav),
        // Live reloads (reconnect watchdog, "Go to live") re-resolve through
        // the source: Stalker create_link tokens are single-use, so the
        // originally resolved URL is dead after any portal-side kill.
        resolveAgain: () => playRepo.resolve(channel),
      );
      // The adopted native handoff pushes a *transparent, non-animated* route:
      // PlayerScreen stays see-through while the native Activity launches, so
      // this screen (with the preview's frozen last frame) remains visible
      // until the Activity's first frame — no black flash (see
      // PlayerScreen._transparentHandoff).
      // Start opening immediately. The default Material route animates for
      // ~300 ms while the player is already resolving/decoding, which makes
      // preview→fullscreen feel slower on every platform and delays the first
      // visible frame behind an opaque transition. Native Android adoption
      // remains transparent; ordinary routes are opaque but non-animated.
      final route = PageRouteBuilder<bool>(
        opaque: !adoptNative,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => buildPlayer(),
      );
      // The embedded seamless handoff hands `_preview.player` to the fullscreen
      // route, so from here until the pop that one engine has two live-EOF
      // watchdogs on it. Silence the preview's for the duration — the
      // fullscreen one owns recovery, and the preview's would reopen the stream
      // under it and reset the volume to the preview's mute state (see
      // [LivePreviewController.adoptedByFullscreen]).
      _preview.adoptedByFullscreen = decision.adoptsEmbeddedPreview;
      opened = true;
      final hotSwapped = await navigator.push<bool>(route) ?? false;
      debugPrint('iptvs-guide push returned hot=$hotSwapped mounted=$mounted');
      // The push (and whatever PlayerScreen did while up) completed — a
      // failure past this point isn't the stop-and-resolve-fresh setup
      // failing, so the catch block no longer needs to restart the preview.
      restorePreviewOnFailure = false;
      DiagnosticsLog.instance.add(
        'library',
        'fullscreen returned hotSwapped=$hotSwapped mounted=$mounted '
            'previewStream=${_preview.stream != null}',
      );
      if (!mounted) return;
      debugPrint('iptvs-guide post-pop mounted=true');
      // The session left the channel it was launched on. Whatever the handoff
      // decision was, the preview must not come back on the *launch* channel:
      // it would caption and play something the user navigated away from
      // minutes ago, and on an adopted engine it would be the one still
      // holding this account's single connection.
      final zapped = zap.zapped;
      if (zapped && decision.seamless) {
        // The adopted engine really is playing the zapped-to channel, so say
        // so before anything acts on the controller's state — an EOF landing
        // in this window would otherwise restart the launch channel.
        _preview.adoptFullscreenChannel(
          zap.playing.channel,
          from: _repoFor(zap.playing.config),
          bufferPreset: _bufferPresetForChannel(zap.playing.channel),
        );
      }
      switch (decidePreviewReturn(
        hotSwapped: hotSwapped,
        resumePreviewOnReturn: resumePreviewOnReturn,
        zapped: zapped,
        decision: decision,
        previewHasStream: _preview.stream != null,
      )) {
        case PreviewReturnAction.discardPlayer:
          // The fullscreen player re-pointed this player's video output at the
          // Windows native HDR surface, which just tore down — no longer safe
          // to reuse for the preview's embedded texture.
          await _preview.discardPlayer();
        case PreviewReturnAction.stop:
          await _preview.stop(clearSelection: true);
        case PreviewReturnAction.restartOnEndedChannel:
          // Stop before starting: whatever the preview holds (the launch
          // channel, or the adopted engine the zap drove) owns the account's
          // one connection, and the fresh resolve needs it.
          final ended = zap.playing;
          await _preview.stop();
          if (!mounted) break;
          await _preview.start(
            ended.channel,
            muted: previewWasMuted,
            from: _repoFor(ended.config),
            bufferPreset: _bufferPresetForChannel(ended.channel),
            aspectLabel: _aspectLabelFor(
              _configForChannel(ended.channel),
              ended.channel.id,
            ),
          );
        case PreviewReturnAction.restartSameChannel:
          // Same-channel cross-engine stop is the one stop case that restarts:
          // the preview was stopped only to free the connection/token for the
          // other engine (Linux native mpv / iOS AVPlayer), not because the
          // user left the channel.
          await _preview.start(
            channel,
            muted: previewWasMuted,
            from: playRepo,
            bufferPreset: _bufferPresetForChannel(channel),
            aspectLabel: _aspectLabelFor(
              _configForChannel(channel),
              channel.id,
            ),
          );
        case PreviewReturnAction.resumeAdopted:
          await _preview.play();
          if (previewWasMuted) await _preview.setMuted(true);
        case PreviewReturnAction.resumePaused:
          // A same-channel non-adopted fullscreen paused the preview above;
          // resume it now that we're back (matches the catch-up path). A
          // stopped preview (different channel) is intentionally not
          // restarted.
          await _preview.play();
        case PreviewReturnAction.none:
          break;
      }
      // Only now: the restore above is the preview's own re-entry, and
      // `PlayerScreen.dispose` (which pauses the adopted player and drops its
      // `completed` subscription) is not guaranteed to have finished when the
      // route popped. Handing recovery back any earlier lets a `completed`
      // landing in that window restart the channel underneath the restore — and
      // on the `hotSwapped` branch, restart a player about to be discarded.
      _preview.adoptedByFullscreen = false;
      _followZapRange(zap);
      _restoreListFocusAfterPlayback();
    } catch (e) {
      if (restorePreviewOnFailure) {
        DiagnosticsLog.instance.add(
          'library',
          'fullscreen stop-resolve failed — restarting preview '
              'channel=${channel.id}',
        );
        try {
          await _preview.start(
            channel,
            muted: previewWasMuted,
            from: playRepo,
            bufferPreset: _bufferPresetForChannel(channel),
            aspectLabel: _aspectLabelFor(
              _configForChannel(channel),
              channel.id,
            ),
          );
        } catch (_) {}
      }
      messenger.showSnackBar(
        SnackBar(
              content: Text(_l10n.playbackErrorPlay(redactText('$e'))),
            ),
      );
    } finally {
      // Belt-and-braces for the throw-before-pop path: a preview left marked as
      // adopted would never recover from an EOF again.
      _preview.adoptedByFullscreen = false;
      // Outlives the route by exactly this block — `PlayerScreen.dispose`
      // unhooks itself, and the return leg above has finished reading it.
      pendingCatchup = zap.pendingCatchup;
      if (opened) _zapRecall = zap.recall;
      zap.dispose();
      if (mounted) setState(() => _resolving = false);
    }
    await _runPendingZapRequest(pendingCatchup);
  }

  /// Resolve [channel] and play it fullscreen directly, bypassing the preview
  /// flow (used by zap and the EPG grid).
  Future<void> _playChannelFullscreen(
    Channel channel, {
    List<Channel>? zapChannels,
    String? zapCategoryId,
    String? zapLabel,
  }) async {
    if (_resolving) return;
    // Set before the resolve (not just before the push): _openLivePlayer's
    // own guard only takes effect once it's called, and resolve() itself can
    // take a while (Stalker create_link), leaving a window for a second
    // activation to slip past the `if (_resolving) return` above and
    // double-push. _openLivePlayer's finally resets this once it runs; the
    // finally below only fires (i.e. `_resolving` is still true) when
    // resolve() itself threw before ever reaching it.
    setState(() => _resolving = true);
    final messenger = _messenger;
    try {
      final stream = await widget.repo.resolve(channel);
      if (!mounted) return;
      await _openLivePlayer(
        channel,
        stream,
        reusePreview: false,
        zapChannels: zapChannels,
        zapCategoryId: zapCategoryId,
        zapLabel: zapLabel,
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
              content: Text(_l10n.playbackErrorPlay(redactText('$e'))),
            ),
      );
    } finally {
      if (mounted && _resolving) setState(() => _resolving = false);
    }
  }

  /// Zap straight back to the previously played live channel — classic
  /// "last channel" recall.
  Future<void> _zapToPreviousChannel() async {
    final id = _previousPlayedLiveChannelId;
    final channel = id == null ? null : _findChannelById(id);
    if (channel != null) await _playChannelFullscreen(channel);
  }

  /// `CH+` / `CH-` on a TV remote while this list owns the screen.
  ///
  /// The in-player zapping rule, applied to the list: the *next* channel is the
  /// next row **down**, both ends wrap, and the key does what OK on that row
  /// would do — on a TV that starts its (silent) preview, on a phone it opens
  /// the player. Dedicated channel keys are unambiguous, so this ignores the
  /// chrome and the current focus ring, exactly like the player's own policy.
  ///
  /// The list used to bind nothing to these two codes, so a remote's channel
  /// rocker did nothing at all on the screen the user watches from.
  void _stepChannel(int delta) {
    if (_tab != ContentKind.live || _resolving) return;
    final visible = _focus.visibleChannels();
    if (visible.isEmpty) return;
    final length = visible.length;
    final target =
        ((_focus.selectedChannelIndex + delta) % length + length) % length;
    _focus.selectChannel(target);
    final channel = _focus.selectedChannel;
    if (channel == null) return;
    final playRepo = _repoForChannel(channel);
    if (!isWideLayout(MediaQuery.sizeOf(context))) {
      // No preview pane on a narrow layout: the key means "watch that
      // channel", so it opens the player, exactly like the row's OK.
      unawaited(_play(channel));
      return;
    }
    // With a preview pane the key **retargets the preview**, never the
    // fullscreen route: OK on a channel whose preview is already running opens
    // the player, and a rocker must not do that just because it came back to a
    // channel that is still previewing.
    unawaited(
      _preview.start(
        channel,
        muted: true,
        from: playRepo,
        bufferPreset: _bufferPresetForChannel(channel),
        aspectLabel: _aspectLabelFor(_configForChannel(channel), channel.id),
      ),
    );
  }

  /// Open the TV-guide grid for the currently visible channels.
  ///
  /// The player asked for the guide as it closed (see [playerGuideRequests]).
  void _onGuideRequested() {
    unawaited(_openGuideWhenCurrent());
  }

  /// Opens the guide once this screen is the visible route again.
  ///
  /// **Not driven by the `Navigator.push` future**: closing the native player
  /// Activity disposes the Dart player route without completing the future the
  /// list is awaiting, so that continuation never runs (measured in the device
  /// log — the chain stopped right after `nativeClosed`). The listener plus a
  /// bounded wait for this route to become current is what actually works.
  Future<void> _openGuideWhenCurrent() async {
    for (var attempt = 0; attempt < 30; attempt++) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        await _openEpgGrid(
          initialChannelId: playerGuideChannelId,
          resumeChannelId: playerGuideChannelId,
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> _openEpgGrid({
    String? initialChannelId,
    String? resumeChannelId,
  }) async {
    unawaited(_preview.stop());
    debugPrint('iptvs-guide open grid channel=$initialChannelId');
    // The grid is single-source by construction: it takes one repository and
    // resolves every play through it, and its guide rows come from that
    // source's `programmes`. Handing it the cross-source list would show an
    // empty guide and then resolve a foreign channel against the wrong
    // provider, so that view opens the grid over the active source's channels
    // instead of its own rows.
    final requested = initialChannelId;
    final all = _live.channels;
    // **The categories stay in force.** The guide shows the same channels the
    // list shows; opening it on the full catalogue ignored the selection the
    // viewer had made (reported as "the guide opens on All channels").
    final channels = _categoryId == kAllSourcesFavoritesCategoryId
        ? List<Channel>.of(all)
        : List<Channel>.of(_visible);
    // The playing channel may sit outside the active category — zapping moves
    // within the whole catalog — so it is appended when the filter hid it, and
    // the cursor can still land on it. Everything else stays filtered.
    if (requested != null &&
        !channels.any((channel) => channel.id == requested)) {
      for (final channel in all) {
        if (channel.id == requested) {
          channels.add(channel);
          break;
        }
      }
    }
    // A play started *from* the guide leaves the guide: the player is pushed
    // over the list, so closing the grid first is what makes Back from the
    // player land on the channel list instead of the grid the viewer picked
    // from (reported). `leftViaPlayback` keeps the resume-on-exit below from
    // starting the same channel a second time.
    String? playedFromGuide;
    var leftViaPlayback = false;
    final navigator = Navigator.of(context);
    final guideRange = _liveRangeIdentity;
    await navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => EpgGridScreen(
          repo: widget.repo,
          channels: channels,
          onPlayChannel: (channel) {
            playedFromGuide = channel.id;
            leftViaPlayback = true;
            navigator.pop();
            unawaited(
              // The grid's Up/Down already walks this list; the player's should
              // walk the same one — and name it. The grid is filtered by the
              // same category, so its quick list opens captioned with that
              // category, not "All channels".
              _playChannelFullscreen(
                channel,
                zapChannels: channels,
                zapCategoryId: guideRange.id,
                zapLabel: guideRange.label,
              ),
            );
          },
          onPlayArchive: (channel, programme) {
            playedFromGuide = channel.id;
            leftViaPlayback = true;
            navigator.pop();
            unawaited(_playCatchup(channel, programme));
          },
          initialChannelId: initialChannelId,
        ),
      ),
    );
    // **Leaving the guide returns to the channel, not to the list.** When the
    // guide was opened from playback (`resumeChannelId`), backing out of it
    // puts the viewer back on what they were watching — or on the last channel
    // they started from it. Without this the player had been closed to make
    // room for the guide and the viewer landed on the channel list.
    if (!mounted || leftViaPlayback || resumeChannelId == null) return;
    final resumeId = playedFromGuide ?? resumeChannelId;
    Channel? target;
    for (final channel in all) {
      if (channel.id == resumeId) {
        target = channel;
        break;
      }
    }
    if (target == null || _resolving) return;
    unawaited(_playChannelFullscreen(target));
  }

  /// Phone-only: open a compact, silent preview of [channel] in a bottom
  /// sheet (tap on a tile still goes straight to fullscreen). Reuses the single
  /// preview player; the sheet's Play button hands off to fullscreen.
  ///
  /// The preview is **silent**, like the TV hover preview: it starts while the
  /// user is still browsing, and audio from a stream nobody chose is noise
  /// rather than a feature. Sound arrives with the fullscreen handoff.
  Future<void> _showPreviewSheet(Channel channel) async {
    if (_resolving) return;
    // The owning source. This path used to resolve every row through the
    // *active* repository, including a cross-source favorite — the "never
    // preview a foreign row" rule was enforced on the OK and hover paths but
    // not here, so a long-press in the cross-source view asked provider A for
    // provider B's channel id.
    final previewRepo = _repoForChannel(channel);
    final foreign = !identical(previewRepo, widget.repo);
    final previousFocus = FocusManager.instance.primaryFocus;
    unawaited(
      _preview.start(
        channel,
        muted: true,
        from: previewRepo,
        bufferPreset: _bufferPresetForChannel(channel),
        aspectLabel: _aspectLabelFor(_configForChannel(channel), channel.id),
      ),
    );
    // Set when Play hands the preview to fullscreen — the handoff owns the
    // preview's lifecycle from there (stopped when fullscreen exits), so the
    // post-sheet cleanup below must leave it alone.
    var handedOff = false;
    final epg = _epgFor(
      channel,
      foreign: foreign,
      sourceId: previewRepo.source.id,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => PhonePreviewSheet(
        preview: _preview,
        channel: channel,
        // A cross-source row's guide and favorite state live under its own
        // source id, not the active controllers' — see `_epgFor`.
        now: epg.now,
        next: epg.next,
        // A cross-source row is favorited by definition when the sheet opens,
        // so `true` is the right *initial* value — the sheet keeps its own
        // optimistic state from there.
        favorite: foreign ? true : _isFavorite(ContentKind.live, channel.id),
        // A real toggle, not the list row's unfavorite-only action: the sheet
        // flips its own star, so wiring the row's callback here left a second
        // tap unable to put the favorite back — the star read "not favorited"
        // and tapping it did nothing.
        onToggleFavorite: () => foreign
            ? unawaited(
                _toggleForeignFavorite(previewRepo.source.id, channel.id),
              )
            : _toggleFavorite(ContentKind.live, channel.id),
        onCatchup: channel.hasArchive ? () => _showCatchupSheet(channel) : null,
        onPlay: () {
          final stream = _preview.stream;
          Navigator.of(sheetContext).pop();
          if (stream != null && _isPreviewing(channel)) {
            handedOff = true;
            // A native preview hands off seamlessly (the fullscreen Activity
            // adopts its engine); the media_kit fallback still opens fresh.
            // Either way there's no panel to return to, so the preview is
            // stopped when fullscreen exits rather than resumed.
            unawaited(
              _openLivePlayer(
                channel,
                stream,
                reusePreview: _preview.nativeActive,
                resumePreviewOnReturn: false,
                repo: previewRepo,
              ),
            );
          } else {
            unawaited(_play(channel));
          }
        },
      ),
    );
    if (!handedOff) await _preview.stop(clearSelection: true);
    _restoreFocusAfterModal(previousFocus);
  }

  /// Open the catch-up picker for an archive-capable [channel]: list its cached
  /// past programmes and play the chosen one via [_playCatchup].
  Future<void> _showCatchupSheet(Channel channel) async {
    if (_resolving) return;
    final messenger = _messenger;
    final programmes = await widget.repo.archiveProgrammes(channel);
    if (!mounted) return;
    if (programmes.isEmpty) {
      messenger.showSnackBar(
        SnackBar(content: Text(_l10n.catchupNoGuideCached)),
      );
      return;
    }
    final previousFocus = FocusManager.instance.primaryFocus;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => CatchupSheet(
        channel: channel,
        // Most recent first.
        programmes: programmes.reversed.toList(),
        onPlay: (programme) {
          Navigator.of(sheetContext).pop();
          unawaited(_playCatchup(channel, programme));
        },
      ),
    );
    _restoreFocusAfterModal(previousFocus);
  }

  /// Resolve a past [programme] to a catch-up stream and open it fullscreen.
  ///
  /// [repo]/[config] name the **owning** source when the channel isn't the
  /// active one — a cross-source favorite, or a row the in-player quick list
  /// picked out of a re-ranged session. Everything about a catch-up open is
  /// per-owning-source for the same reasons a live open is (resolve, buffer
  /// preset, stored aspect).
  Future<void> _playCatchup(
    Channel channel,
    Programme programme, {
    LibraryRepository? repo,
    SourceConfig? config,
  }) async {
    if (_resolving) return;
    final playRepo = repo ?? widget.repo;
    final playConfig = config ?? _configForChannel(channel);
    setState(() => _resolving = true);
    final navigator = Navigator.of(context);
    final messenger = _messenger;
    try {
      await _preview.pause();
      DiagnosticsLog.instance.add(
        'library',
        'open catch-up source=${playRepo.source.name} channel=${channel.name} programme=${programme.title} start=${programme.start.toIso8601String()}',
      );
      // The owning repository, not the active one: a catch-up row from the
      // cross-source Favorites view belongs to the provider that published it,
      // and the record is keyed by that id.
      _notePlayedChannel(channel.id, sourceId: playRepo.source.id);
      final stream = await playRepo.resolveArchive(channel, programme);
      if (!mounted) return;
      await navigator.push(
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            title: _channelTitleLabel(channel, programme.title),
            stream: stream,
            sourceName: playRepo.source.name,
            bufferPreset: bufferPresetFromName(playConfig.bufferPresetName),
            initialAspectLabel: _aspectLabelFor(playConfig, channel.id),
            initialAspectPinned: _aspectPinnedFor(playConfig, channel.id),
            onAspectChanged: _persistGlobalAspect,
            onAspectPinned: (label, _) =>
                _persistAspectPin(playConfig, channel.id, label),
            epgNow: programme,
            // Catch-up is deliberately memoised under its own key rather than
            // the live channel's: an archive URL can be a different container
            // than the live one, and conflating them would let a catch-up
            // AVPlayer failure permanently downgrade the live channel to SDR
            // (or vice versa).
            iosEngineKey: 'catchup:${channel.id}',
          ),
        ),
      );
      if (_preview.stream != null && mounted) await _preview.play();
      _restoreListFocusAfterPlayback();
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
              content: Text(_l10n.playbackErrorCatchup(redactText('$e'))),
            ),
      );
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  /// Runs whatever the just-closed zap session asked for on its way out.
  ///
  /// Today that is exactly one thing: catch-up picked from the in-player
  /// quick list. The player ends its own live session (the controller calls
  /// `onExitRequested`) and the request is carried out *here*, after the
  /// route has popped and the preview return leg has run — see
  /// [LiveZapController.pendingCatchup] for why catch-up doesn't play in
  /// place on the live route.
  Future<void> _runPendingZapRequest(
    ({ZapEntry entry, Programme programme})? pending,
  ) async {
    if (pending == null || !mounted) return;
    await _playCatchup(
      pending.entry.channel,
      pending.programme,
      repo: _repoFor(pending.entry.config),
      config: pending.entry.config,
    );
  }

  Future<void> _openMedia(MediaItem item) async {
    final messenger = _messenger;
    try {
      DiagnosticsLog.instance.add(
        'library',
        'open ${item.kind.name} source=${widget.repo.source.name} title=${item.title} id=${item.id}',
      );
      // "Play movies immediately": skip the details sheet and hand the
      // catalogue row straight to playback. `_playMedia` resolves the stream
      // itself and still honours the saved resume position; the details fetch
      // is only there to enrich the sheet.
      if (item.kind == ContentKind.movie &&
          await const AppSettingsStore().movieQuickPlay()) {
        await _playMedia(item, siblings: _movieSiblings(item));
        return;
      }
      final detailed = await widget.repo.mediaDetails(item);
      if (!mounted) return;
      _replaceMediaItem(_sameSortPosition(detailed, item));
      _showMediaDetails(detailed);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
              content: Text(_l10n.playbackErrorOpen(redactText('$e'))),
            ),
      );
    }
  }

  /// The details payload, with the **catalogue row's** release year kept.
  ///
  /// The movie/series grid sorts newest-first by release year, and a provider's
  /// `get_vod_info` can report a different `releasedate` than the
  /// `get_vod_streams` row the card came from. Replacing the grid row with the
  /// details payload therefore re-sorts the card to another page and it vanishes
  /// from under the user — while the change is in-memory only (the cache still
  /// holds the catalogue row), so a restart puts the card back. Opening a card
  /// must not move it: keep the catalogue's year in the grid and let the details
  /// sheet show the detailed one.
  MediaItem _sameSortPosition(MediaItem detailed, MediaItem catalogue) {
    if (detailed.year == catalogue.year) return detailed;
    return MediaItem(
      id: detailed.id,
      title: detailed.title,
      kind: detailed.kind,
      parentId: detailed.parentId,
      categoryId: detailed.categoryId,
      poster: detailed.poster,
      backdrop: detailed.backdrop,
      description: detailed.description,
      year: catalogue.year,
      rating: detailed.rating,
      durationSeconds: detailed.durationSeconds,
      seasonNumber: detailed.seasonNumber,
      episodeNumber: detailed.episodeNumber,
      providerId: detailed.providerId,
      extra: detailed.extra,
    );
  }

  /// The sibling list a movie steps through, or null when there is none.
  ///
  /// **Movies only.** A series card steps through nothing here — the meaningful
  /// siblings of a series are its *episodes*, and those come from the season list
  /// in the series browser, already wired. Handing a series card the other series
  /// in the grid would invent a "next" the user never saw as a sequence.
  ///
  /// The loaded snapshot is passed by reference and is not copied or indexed:
  /// `vodStepIndex` is an index computation, so a 29k-item catalogue costs
  /// nothing to carry and there is no second list to keep in step with the grid.
  ///
  /// An item that is *not* in that snapshot — a rail entry for something the
  /// current category never loaded, say — yields a null session, because
  /// `_vodStepFor` looks the id up and declines on a miss. That is deliberate
  /// and is the safety property here: this list is the *active* tab's, so a
  /// caller that could hand us a foreign item gets no step pair rather than a
  /// neighbour from the wrong provider. Resolution already goes through the
  /// active repository ([_playMedia]), so the two agree about what "sibling"
  /// can mean.
  List<MediaItem>? _movieSiblings(MediaItem item) {
    if (item.kind != ContentKind.movie) return null;
    // The list the viewer is actually looking at — category, All, a search, a
    // set of favourites, with "hide watched" already applied — is the list
    // "next" must walk. The snapshot behind it can be a different (or wider)
    // view, and a rail item (Continue watching) may not be in the current
    // category at all; using it made stepping *and* the double-tap/auto-advance
    // pair silently unavailable for those titles.
    final visible = _visibleMedia(item.kind);
    if (visible.length >= 2 && visible.any((m) => m.id == item.id)) {
      return visible;
    }
    final items = _media(item.kind).snapshot?.items;
    if (items == null || items.length < 2) return null;
    return items;
  }

  /// The VOD step session for [item] among [siblings], or null when the caller
  /// had no list or the item is not in it.
  ///
  /// **The `indexWhere` miss is a real case, not a defensive flourish**: an
  /// episode opened from a *different* season's list, or a title resumed from the
  /// continue-watching rail, arrives with siblings that do not contain it. The
  /// answer is "no pair", because `VodStepSession` asserts a cursor that
  /// addresses its own list — passing `-1` would throw inside the route's
  /// constructor, i.e. a crash on a perfectly ordinary resume.
  VodStepSession? _vodStepFor(MediaItem item, List<MediaItem>? siblings) {
    if (siblings == null || siblings.isEmpty) return null;
    final index = siblings.indexWhere((sibling) => sibling.id == item.id);
    if (index < 0) return null;
    return VodStepSession(
      items: siblings,
      index: index,
      // Movies/series always resolve against the active source, and this route
      // has the repository in hand — the session's callback exists so an episode
      // could pass its season's `parent` through, which `resolveMedia` reads off
      // the item itself when present.
      resolve: (MediaItem target) => widget.repo.resolveMedia(target),
    );
  }

  void _replaceMediaItem(MediaItem replacement) {
    _media(replacement.kind).replaceItems({replacement.id: replacement});
  }

  /// Play a movie/episode fullscreen, auto-resuming from any saved position
  /// unless [fromStart]. The player persists the new position (periodically,
  /// on exit, and via the Android native player's close payload).
  Future<void> _playMedia(
    MediaItem item, {
    bool fromStart = false,
    List<MediaItem>? siblings,
  }) async {
    if (_resolving) return;
    setState(() => _resolving = true);
    final navigator = Navigator.of(context);
    final messenger = _messenger;
    try {
      DiagnosticsLog.instance.add(
        'library',
        'resolve ${item.kind.name} source=${widget.repo.source.name} title=${item.title} id=${item.id}',
      );
      // Read the resume point and the two auto-advance preferences in parallel
      // and cap how long they can hold up the route. Background guide/catalog
      // writes share the one SQLite connection (and a long EPG write can hold
      // it for many seconds), while a stuck keychain read can do the same;
      // awaiting them unbounded left the list's resolving bar running forever
      // and the player window never opened. If the resume lookup misses the
      // cap, the player still receives the future and seeks when it lands.
      final settings = const AppSettingsStore();
      final resumeFuture = fromStart
          ? null
          : widget.repo.db.readPlaybackPosition(
              widget.repo.source.id,
              item.kind,
              item.id,
            );
      final autoPlayFuture = settings.autoPlayNextVideo();
      final nextBehaviorFuture = settings.nextVideoPlayedBehavior();
      final resumeLookupFuture = resumeFuture == null
          ? Future.value((value: null as PlaybackPosition?, timedOut: false))
          : awaitPlayOpenSideData<PlaybackPosition?>(
              future: resumeFuture,
              fallback: null,
              label: 'resume lookup',
              onTimeout: (message) =>
                  DiagnosticsLog.instance.add('library', message),
            );
      final autoPlayLookupFuture = awaitPlayOpenSideData<bool>(
        future: autoPlayFuture,
        fallback: false,
        label: 'auto-play preference',
        onTimeout: (message) => DiagnosticsLog.instance.add('library', message),
      );
      final nextBehaviorLookupFuture =
          awaitPlayOpenSideData<NextVideoPlayedBehavior>(
            future: nextBehaviorFuture,
            fallback: NextVideoPlayedBehavior.resumeOrSkip,
            label: 'next-video preference',
            onTimeout: (message) =>
                DiagnosticsLog.instance.add('library', message),
          );
      final (resumeLookup, autoPlayLookup, nextBehaviorLookup) = await (
        resumeLookupFuture,
        autoPlayLookupFuture,
        nextBehaviorLookupFuture,
      ).wait;
      final resume = resumeLookup.value;
      final autoPlayNext = autoPlayLookup.value;
      final nextBehavior = nextBehaviorLookup.value;
      final stream = await widget.repo.resolveMedia(item);
      if (!mounted) return;
      if (_tab == ContentKind.movie || _tab == ContentKind.series) {
        _media(_tab).setLastPlayed(item.id);
      }
      await navigator.push(
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            title: item.title,
            stream: stream,
            sourceName: widget.repo.source.name,
            description: item.description,
            mediaItem: item,
            describe: widget.repo.describeMedia,
            vodStep: _vodStepFor(item, siblings),
            // Movies/series are always the active source — only live rows can
            // belong to another one.
            bufferPreset: bufferPresetFromName(widget.config.bufferPresetName),
            initialAspectLabel: _aspectLabelFor(widget.config, item.id),
            initialAspectPinned: _aspectPinnedFor(widget.config, item.id),
            onAspectChanged: _persistGlobalAspect,
            onAspectPinned: (label, key) =>
                _persistAspectPin(widget.config, key ?? item.id, label),
            playback: PlaybackContext(
              db: widget.repo.db,
              sourceId: widget.repo.source.id,
              kind: item.kind,
              itemId: item.id,
              resumeFrom: resume?.position,
              resumeDuration: resume?.duration,
              pendingResume: resumeLookup.timedOut ? resumeFuture : null,
              autoPlayNext: autoPlayNext,
              nextBehavior: nextBehavior,
            ),
            iosEngineKey: item.id,
          ),
        ),
      );
      // The rail reflects the position just saved by the player.
      unawaited(_media(ContentKind.movie).loadContinueWatching());
      unawaited(_media(ContentKind.series).loadContinueWatching());
      _restoreListFocusAfterPlayback();
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
              content: Text(_l10n.playbackErrorPlay(redactText('$e'))),
            ),
      );
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _showMediaDetails(MediaItem item) async {
    // Saved resume point (if any) drives the sheet's Resume / From-start pair.
    final resume =
        item.kind == ContentKind.movie || item.kind == ContentKind.episode
        ? await widget.repo.db.readPlaybackPosition(
            widget.repo.source.id,
            item.kind,
            item.id,
          )
        : null;
    if (!mounted) return;
    final previousFocus = FocusManager.instance.primaryFocus;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: AppColors.panel,
      // Without `isScrollControlled` a modal sheet is capped at 9/16 of the
      // screen height — 202 px on a 360-tall landscape phone, where the poster
      // alone is 180. The inner `SingleChildScrollView` still sizes to its
      // content, so a short movie sheet stays short; this only lifts the
      // ceiling for sheets that have something to show.
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxWidth: 720,
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      builder: (context) => MediaDetailsSheet(
        repo: widget.repo,
        item: item,
        favorite: _isFavorite(item.kind, item.id),
        onToggleFavorite: () => _toggleFavorite(item.kind, item.id),
        onChanged: _replaceMediaItem,
        resume: resume,
        // Episodes picked in the series browser play through the same path as
        // movies, so "Continue watching" reloads on return (the sheet used to
        // push its own player, which skipped that reload — the series rail then
        // went stale until a manual refresh).
        onPlayEpisode: (episode, siblings) =>
            _playMedia(episode, siblings: siblings),
        onPlay:
            item.kind == ContentKind.movie || item.kind == ContentKind.episode
            ? () {
                Navigator.of(context).pop();
                _playMedia(item, siblings: _movieSiblings(item));
              }
            : null,
        onPlayFromStart: resume != null
            ? () {
                Navigator.of(context).pop();
                _playMedia(
                  item,
                  fromStart: true,
                  siblings: _movieSiblings(item),
                );
              }
            : null,
      ),
    );
    _restoreFocusAfterModal(previousFocus);
  }

  String _fmt(int n) => n.toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'),
    (m) => '${m[1]},',
  );

  String _ago(AppLocalizations l10n, DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return l10n.mediaJustNow;
    if (d.inMinutes < 60) return l10n.mediaMinutesAgo(d.inMinutes);
    if (d.inHours < 24) return l10n.mediaHoursAgo(d.inHours);
    return l10n.mediaDaysAgo(d.inDays);
  }

  String _statusLine(AppLocalizations l10n, int count) {
    final b = StringBuffer(l10n.liveChannelsCount(_fmt(count)));
    if (_live.syncedAt != null) {
      final ago = _ago(l10n, _live.syncedAt!);
      b.write(
        _live.fromCache
            ? l10n.liveStatusCachedSynced(ago)
            : l10n.liveStatusSynced(ago),
      );
    }
    // The channel list no longer waits for the guide, so these are the only
    // things that distinguish "still downloading" and "every guide failed" from
    // "this source has no guide" — which is exactly the question a user asks
    // when the EPG column is blank after a reload. Only the second is something
    // they can act on, and it is deliberately not shown while a cached guide is
    // still standing in for the failed one.
    if (_live.epgRefreshing) {
      b.write(l10n.liveStatusUpdatingGuide);
    } else if (_live.epgUnavailable) {
      b.write(l10n.liveStatusGuideUnavailable);
    }
    return b.toString();
  }

  String _mediaStatusLine(AppLocalizations l10n, ContentKind kind, int count) {
    final snap = _media(kind).snapshot;
    final label = kind == ContentKind.movie
        ? l10n.mediaNounMovies
        : l10n.mediaNounSeries;
    final searching = _query.trim().length >= 2;
    // `count` is what is loaded right now; `itemsTotal` is what the cache holds
    // for this category. Saying just "Showing 240" read as "the catalogue has
    // 240" when the loaded window was all the list held so far, so name the
    // total when there is more (and never "of 0": provider-paged snapshots do
    // not carry one).
    final total = searching ? 0 : (snap?.itemsTotal ?? 0);
    final b = StringBuffer(
      searching
          ? l10n.mediaStatusFound(_fmt(count), label)
          : total > count
          ? l10n.mediaStatusShowingOf(_fmt(count), _fmt(total), label)
          : l10n.mediaStatusShowing(_fmt(count), label),
    );
    final categoryId = _media(kind).categoryId;
    if (categoryId == kFavoritesCategoryId) {
      b.write(l10n.mediaStatusInFavorites);
    } else if (categoryId != null) {
      MediaCategory? category;
      for (final candidate in snap?.categories ?? const <MediaCategory>[]) {
        if (candidate.id == categoryId) {
          category = candidate;
          break;
        }
      }
      if (category != null) b.write(l10n.mediaStatusInCategory(category.title));
    }
    if (_media(kind).hideWatched) b.write(l10n.mediaStatusWatchedHidden);
    // Pages are only worth naming where the user asks for the next one with a
    // **gesture that has a visible stop** (a television's Down on the last row).
    // Everywhere else the list is infinite-scroll — the next window loads
    // itself — so a "pages 1/34" readout is noise about machinery the user
    // never touches.
    final explicitPaging = isTelevision;
    if (explicitPaging && snap != null && snap.totalPages > 1) {
      b.write(l10n.mediaStatusPages(snap.loadedPages, snap.totalPages));
    }
    if (snap?.syncedAt != null) {
      final ago = _ago(l10n, snap!.syncedAt!);
      b.write(
        snap.fromCache
            ? l10n.liveStatusCachedSynced(ago)
            : l10n.liveStatusSynced(ago),
      );
    }
    return b.toString();
  }

  // Jump the active list/grid back to the top after a tab/category change so the
  // new content isn't shown scrolled to the previous position. Post-frame so the
  // new list has attached before we move it.
  void _scrollToTop() {
    final controller = _tab == ContentKind.live
        ? _scrollController
        : _media(_tab).scrollController;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (controller.hasClients) controller.jumpTo(0);
    });
  }

  void _selectTab(ContentKind kind) {
    // A hidden section is not a destination: the tab row does not draw it and
    // the notifier sends the list to a visible one before this can be reached.
    if (_tab == kind || !_visibleTabs.contains(kind)) return;
    final previous = _tab;
    if (previous == ContentKind.live && kind != ContentKind.live) {
      unawaited(_preview.stop());
    }
    if (previous != ContentKind.live) {
      _media(previous).clearSearch();
      _clearMediaJumpTarget(previous);
      _clearMediaJumpTarget(kind);
    }
    setState(() {
      _tab = kind;
      _query = '';
      _searchController.clear();
      _searchTimer?.cancel();
    });
    DiagnosticsLog.instance.add(
      'library',
      'tab source=${widget.repo.source.name} ${previous.name}->${kind.name}',
    );
    if (kind != ContentKind.live && _media(kind).snapshot == null) {
      _loadMediaTab(kind);
    }
    _scrollToTop();
  }

  /// The two-column (TV/desktop) layout, which is the only one with a category
  /// sidebar and preview panel. The coordinator routes the D-pad off this.
  bool _isWide() => mounted && isWideLayout(MediaQuery.sizeOf(context));

  /// The live tab's geometry, read from the **window** `MediaQuery`.
  ///
  /// This is the authority for the two lists' `itemExtent`s *and* for the
  /// coordinator's `index * extent` scroll maths (via [_liveChannelRowExtent] /
  /// [_liveCategoryRowExtent]). `LiveTabView.build` constructs the same metrics
  /// again to size the row *contents*; both must pass identical arguments —
  /// same window size, same `compactWideLayout`, same text scale — or the
  /// selection model scrolls by a height the rows aren't drawn at. A
  /// debug-only assert in `LiveTabView.build` compares the two.
  LiveLayoutMetrics get _liveLayoutMetrics => LiveLayoutMetrics.forSize(
    mounted ? MediaQuery.sizeOf(context) : const Size(1280, 720),
    compactWideLayout: defaultTargetPlatform == TargetPlatform.android,
    textScale: mounted ? MediaQuery.textScalerOf(context).scale(1) : 1.0,
  );

  bool get _liveRowsShowEpg {
    if (_categoryId == kAllSourcesFavoritesCategoryId) {
      return liveRowsShowEpg(
        categoryId: _categoryId,
        hasEpg: _live.now.isNotEmpty,
        hasCrossSourceEpg: _globalFavorites.hasEpg,
        expectsEpg: _live.expectsEpg,
      );
    }
    // The guide is often *partial*: a portal can return programmes for a
    // handful of channels, or for none of the ones this view draws (an XMLTV id
    // that matches nothing, a category the provider never covers). Asking only
    // "did any guide arrive?" then kept every row at its tall 112 px extent
    // while the visible rows had nothing to put in it — the wasted band the
    // rows were reported to show. So the question is about **this view**:
    // tall only when at least one row here can actually print a programme.
    if (_live.expectsEpg && _guideMatchesByIdOnly) {
      // The guide is still downloading, so there is no programme data yet — but
      // an id-only guide can only ever match a channel that **carries an epg
      // id** (`extra['tvgId']`: Xtream's `epg_channel_id`, M3U's `tvg-id`). A
      // catalog with none of those needs no headroom at all, and holding every
      // row tall "while the guide loads" is exactly the dead band being fixed:
      // answer from the channel list instead of waiting for data that cannot
      // arrive. `hasProgramme` still wins: a cached guide can already be on
      // screen while its refresh runs.
      return _filteredEpgFacts.hasId || _filteredEpgFacts.hasProgramme;
    }
    return liveRowsShowEpg(
      categoryId: _categoryId,
      hasEpg: _filteredEpgFacts.hasProgramme,
      hasCrossSourceEpg: _globalFavorites.hasEpg,
      expectsEpg: _live.expectsEpg,
    );
  }

  /// Whether the source's guide can only match by epg id, so a channel without
  /// one will never get a programme from it. False for portals whose guide is
  /// keyed by channel id (Stalker) or that fall back to name matching.
  bool get _guideMatchesByIdOnly => widget.repo.guideMatchesByIdOnly;

  // The scan below walks the catalogue, so it is memoized on the *inputs* that
  // can change the answer. Deliberately **not** keyed on the search query:
  // typing would then flip the whole list between two row heights whenever the
  // query happened to match only channels without a guide.
  (
    String?,
    List<Channel>,
    Set<String>,
    Map<String, Programme>,
    Map<String, Programme>,
  )?
  _filteredEpgKey;
  ({bool hasProgramme, bool hasId}) _filteredEpgCache = (
    hasProgramme: false,
    hasId: false,
  );

  /// What this view can ever put on the rows' second/third/fourth lines.
  ///
  /// [hasProgramme] — some drawn channel has a now/next programme (the guide has
  /// landed and covers it). [hasId] — some drawn channel declares an epg id, so
  /// an id-only guide *could* still cover it.
  ///
  /// Hidden categories are excluded, exactly as the list excludes them, so
  /// hiding the one covered group genuinely collapses the rows.
  ({bool hasProgramme, bool hasId}) get _filteredEpgFacts {
    final channels = _live.channels;
    final now = _live.now;
    final next = _live.next;
    final favoritesView = _categoryId == kFavoritesCategoryId;
    final favs = favoritesView
        ? _favoriteIds(ContentKind.live)
        : const <String>{};
    final key = (_categoryId, channels, favs, now, next);
    final cached = _filteredEpgKey;
    if (cached != null &&
        cached.$1 == key.$1 &&
        identical(cached.$2, key.$2) &&
        identical(cached.$3, key.$3) &&
        identical(cached.$4, key.$4) &&
        identical(cached.$5, key.$5)) {
      return _filteredEpgCache;
    }
    var hasProgramme = false;
    var hasId = false;
    final hidden = _hiddenCategories(ContentKind.live);
    for (final channel in channels) {
      if (favoritesView) {
        if (!favs.contains(channel.id)) continue;
      } else {
        if (hidden.contains(channel.categoryId)) continue;
        if (_categoryId != null && channel.categoryId != _categoryId) {
          continue;
        }
      }
      if (!hasId) {
        final tvg = channel.extra['tvgId'];
        hasId = tvg is String && tvg.isNotEmpty;
      }
      if (!hasProgramme &&
          (now.containsKey(channel.id) || next.containsKey(channel.id))) {
        hasProgramme = true;
      }
      if (hasProgramme && hasId) break;
    }
    _filteredEpgKey = key;
    return _filteredEpgCache = (hasProgramme: hasProgramme, hasId: hasId);
  }

  double _liveChannelRowExtent() =>
      _liveLayoutMetrics.channelRowExtent(_liveRowsShowEpg);

  // ── Per-row geometry ───────────────────────────────────────────────────────
  // A uniform extent made one channel with a guide entry hold every row at
  // 112 px, so a portal whose guide covers a handful of channels showed an
  // empty second half on all the rest. Rows are sized individually now: tall
  // only where a programme is actually drawn (or can still arrive while the
  // guide downloads). The layout is memoized on the inputs that can change it —
  // `_visible` and the guide maps are reassigned rather than mutated, so
  // identity is the cheap test.
  LiveRowLayout? _liveRowLayoutCache;
  (Object?, Object?, Object?, Object?, bool, double, double)? _liveRowLayoutKey;

  LiveRowLayout get _liveRowLayout {
    final visible = _visible;
    final crossSourceView = _categoryId == kAllSourcesFavoritesCategoryId;
    final metrics = _liveLayoutMetrics;
    final plain = metrics.channelRowExtentPlain;
    final tall = metrics.channelRowExtentWithEpg;
    final now = _live.now;
    final next = _live.next;
    final key = (
      visible,
      now,
      next,
      _globalFavorites.items,
      crossSourceView,
      plain,
      tall,
    );
    if (key == _liveRowLayoutKey) return _liveRowLayoutCache!;
    _liveRowLayoutKey = key;
    return _liveRowLayoutCache = LiveRowLayout(
      count: visible.length,
      plain: plain,
      withEpg: tall,
      tallAt: (index) {
        final channel = visible[index];
        if (crossSourceView) {
          final epg = _crossSourceEpgFor(channel);
          return epg.now != null || epg.next != null;
        }
        // **Tall only when there is a programme to draw.** "The guide is on its
        // way" is deliberately *not* a reason: a row that reserves the now/next
        // band before any data exists is exactly the empty card this was
        // reported as (twice). The rows grow when the guide lands — one visible
        // shift, chosen over a list of permanently half-empty cards.
        return now.containsKey(channel.id) || next.containsKey(channel.id);
      },
    );
  }

  /// The layout the live list was last built with, so a change in it can
  /// re-reveal the selection.
  LiveRowLayout? _lastLiveRowLayout;

  /// Re-reveal the selected row when the row *heights* change underneath it.
  ///
  /// The list's scroll offsets are sums of the row heights, so a height that
  /// arrives late (a guide landing, a row with a programme growing, the
  /// cross-source Favorites guide arriving from its own controller) leaves the
  /// cursor on the right row with the list looking somewhere else — the error
  /// grows with the row index, and one press of Up or Down snaps it back.
  ///
  /// Deliberately post-frame: the reveal has to run *after* the list has been
  /// rebuilt with the new geometry, or it computes against the old one again.
  /// The first observation only records the layout — there is nothing to
  /// correct before a list exists.
  void _resyncLiveRowLayout() {
    final layout = _liveRowLayout;
    final previous = _lastLiveRowLayout;
    _lastLiveRowLayout = layout;
    if (previous == null || identical(previous, layout)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.revealSelectedChannel();
    });
  }

  double _liveCategoryRowExtent() => _liveLayoutMetrics.categoryRowExtent;

  /// The last geometry line written, so an unchanged window logs once rather
  /// than once per build.
  String? _loggedLayout;

  /// Deliberately **not** called from `build`. `DiagnosticsLog` is a
  /// `ChangeNotifier` and the diagnostics screen listens to it, so writing a
  /// line mid-build can `markNeedsBuild` a widget this frame has already
  /// built — the classic "setState called during build" assertion, reachable
  /// by resizing the window while the diagnostics screen is open. Dependency
  /// changes are exactly when the geometry moves, and this hook runs outside
  /// the build phase.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _logLayoutGeometry();
  }

  /// Records the window geometry the layout decisions are made from.
  ///
  /// Everything about which browsing UI appears turns on **logical** width
  /// ([kWideLayoutMinWidth], 950): the category side-pane, the live preview
  /// panel, and therefore whether the shared-engine preview path exists at all.
  /// Logical width is physical pixels divided by the device pixel ratio, which
  /// is exactly the quantity a screenshot cannot show — a 3840 px TV reports
  /// 960 at dpr 4.0 and 873 at dpr 4.4, and only one of those gets the two-pane
  /// layout. An export that says the app rendered the phone layout, without
  /// saying what it measured to decide that, sends the reader looking for a
  /// missing category list that was never missing.
  void _logLayoutGeometry() {
    final size = MediaQuery.sizeOf(context);
    final line =
        'layout window=${size.width.toStringAsFixed(0)}x'
        '${size.height.toStringAsFixed(0)} '
        'dpr=${MediaQuery.devicePixelRatioOf(context).toStringAsFixed(2)} '
        'textScale=${MediaQuery.textScalerOf(context).scale(1).toStringAsFixed(2)} '
        'wide=${isWideLayout(size)} tv=$isTelevision';
    if (line == _loggedLayout) return;
    _loggedLayout = line;
    DiagnosticsLog.instance.addAndPrint('library', line);
  }

  /// MENU key / F10: the avatar's menu, without walking to the AppBar.
  ///
  /// Anchored under the avatar's corner so it opens where the eye looks for it;
  /// an empty menu (no callbacks wired) is a no-op.
  void _openProfileMenuFromShortcut() {
    if (widget.onChangeProfile == null &&
        widget.onProfileSettings == null &&
        widget.onSettings == null) {
      return;
    }
    unawaited(
      showProfileMenu(
        context,
        anchor: const Offset(24, 72),
        onChangeProfile: widget.onChangeProfile,
        onProfileSettings: widget.onProfileSettings,
        onSettings: widget.onSettings,
      ),
    );
  }

  /// The content tabs - the top of the Back ladder and the D-pad's ceiling.
  void _focusTabs() {
    // With a single section the row is not drawn at all, so there is nothing to
    // hand focus to; the ceiling above the toolbar is then the AppBar's action
    // row. Doing nothing (the old behaviour) read as "Up is broken" on a box
    // whose other sections are hidden.
    if (_visibleTabs.length < 2) {
      if (_appBarFocusNode.context != null) {
        _appBarFocusNode.requestFocus();
        return;
      }
      // No action row to name (a build without sources/wiring): let the
      // traversal policy try, rather than swallowing the key.
      FocusScope.of(context).focusInDirection(TraversalDirection.up);
      return;
    }
    _tabFocusNodes[_tab]?.requestFocus();
  }

  /// Movies/Series search cell: Up climbs to the content tabs (or the AppBar
  /// when the tab row is hidden), mirroring the live search cell's ceiling.
  /// Down is left to normal body traversal so it lands on the nearest media
  /// control/card/rail row below.
  KeyEventResult _handleMediaSearchKey(FocusNode node, KeyEvent event) {
    if (!_mediaSearchFocusNode.hasFocus) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) return KeyEventResult.handled;
    _focusTabs();
    return KeyEventResult.handled;
  }

  /// Apply a live category filter: OK on a sidebar row, a tap, or the phone
  /// dropdown. The focus coordinator moves OK activation into a non-empty
  /// channel list; pointer/dropdown callers retain their natural focus behavior.
  ///
  /// **The cursor keeps its channel when the new view still draws it** — a
  /// channel listed in several groups, or the same row seen through Favorites.
  /// A filter change is not a jump to another list, so restarting at the top
  /// would lose the row the user was on (and, on the wide layout, retarget the
  /// preview for no reason). Only when that channel is absent does the cursor
  /// go back to the first row, which is the old behavior and the only sensible
  /// landing point for a genuinely different list.
  ///
  /// [scrollToTop] is false only for a reveal that names its own row (a typed
  /// channel number): the caller scrolls to that row, and a deferred
  /// `jumpTo(0)` landing after it would throw the reveal away.
  /// Applies exactly one category (or All/Favorites/cross-source Favorites),
  /// which is also the "only this" gesture in both category controls.
  void _selectCategory(String? categoryId, {bool scrollToTop = true}) {
    _liveFilterIds.clear();
    _applyLiveFilter(categoryId: categoryId, scrollToTop: scrollToTop);
  }

  /// Toggles one category in the live multi-select filter.
  ///
  /// "All channels", Favorites and the cross-source Favorites stay exclusive:
  /// they are different *views*, not filters, so choosing one clears the rest.
  void _toggleLiveCategory(String? categoryId, {bool scrollToTop = true}) {
    if (categoryId == null ||
        categoryId == kFavoritesCategoryId ||
        categoryId == kAllSourcesFavoritesCategoryId) {
      _selectCategory(categoryId, scrollToTop: scrollToTop);
      return;
    }
    final next = Set<String>.of(_liveFilterIds);
    if (!next.remove(categoryId)) next.add(categoryId);
    _applyLiveSelection(next, scrollToTop: scrollToTop);
  }

  /// Applies a category **set**: empty is All, one id is the ordinary single
  /// filter, two or more is the union ([_liveFilterIds]) with no single id.
  void _applyLiveSelection(Set<String> ids, {bool scrollToTop = true}) {
    // An empty id is not a category. It used to arrive from a remembered
    // record written by the multi-select's "Only …" button when that button had
    // been offered for "All channels" (its label fell back to that name): the
    // filter then matched nothing, so the list went blank and stayed blank when
    // the empty value was remembered again. Normalised here, at the one place
    // every selection passes through.
    final clean = ids.where((id) => id.isNotEmpty).toSet();
    _liveFilterIds
      ..clear()
      ..addAll(clean);
    _applyLiveFilter(
      categoryId: clean.length == 1 ? clean.single : null,
      scrollToTop: scrollToTop,
    );
  }

  void _applyLiveFilter({
    required String? categoryId,
    bool scrollToTop = true,
  }) {
    final keepChannelId = _focus.selectedChannelId;
    final union = _liveFilterIds.isNotEmpty;
    setState(() => _categoryId = categoryId);
    // A union has no single active row to point the sidebar cursor at, so leave
    // the cursor where the user last put it instead of jumping to "All".
    if (!union) _focus.syncCategorySelection(categoryId);
    // The kept row is revealed post-frame for the same reason a number jump is:
    // the reveal's offset arithmetic runs against the *outgoing* list's extent
    // (see `_revealChannelInList`), so measuring it before this frame rebuilds
    // would clamp to the wrong place.
    final keepsChannel =
        keepChannelId != null &&
        _visible.any((channel) => channel.id == keepChannelId);
    if (keepsChannel) {
      // `clampSelection` re-finds the row by id in the new view.
      _focus.clampSelection();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == ContentKind.live) {
          _focus.revealSelectedChannel();
        }
      });
    } else {
      _focus.resetChannelSelection();
      _focus.clampSelection();
      if (scrollToTop) _scrollToTop();
    }
    // Every route into a category ends here — the sidebar/OK row, the phone's
    // dropdown, and a number jump that has to leave the current group — so this
    // is the one place the choice is remembered. Written after the state change
    // so the screen never waits on the keychain.
    unawaited(_rememberLiveCategory(categoryId));
  }

  /// Restores the remembered live filter: a plain category id, a favorites/
  /// cross-source id, or the `multi:` encoding of a >=2 selection.
  ///
  /// Called from `initState` (before the catalogue arrives) and again after a
  /// source switch, which is why it only *caches* what it read — the ids are
  /// re-checked against the catalogue by [_dropUnavailableLiveCategory].
  void _restoreLiveCategory() {
    final raw = cachedLiveCategory(widget.repo.source.id);
    // '' is "All" written by an older build (see `_applyLiveSelection`), never
    // a real category id: leaving it as a value filtered the list down to
    // nothing and made the multi-select offer "Only All categories".
    final cached = (raw == null || raw.isEmpty) ? null : raw;
    _liveFilterIds.clear();
    if (cached != null && cached.startsWith(_kMultiLiveCategoryPrefix)) {
      final hidden = _hiddenCategories(ContentKind.live);
      final ids = cached
          .substring(_kMultiLiveCategoryPrefix.length)
          .split(_kLiveCategorySeparator)
          .where((id) => id.isNotEmpty && !hidden.contains(id))
          .toSet();
      _liveFilterIds.addAll(ids);
      // One survivor is just the ordinary single filter, so all the existing
      // single-category checks keep working.
      _categoryId = ids.length == 1 ? ids.single : null;
      return;
    }
    _categoryId = cached;
  }

  /// Persists the live category for this source, and mirrors it into the
  /// boot-time cache so a rebuild of the screen (a profile switch, a source
  /// reload) restores what the user just picked without another keychain read.
  Future<void> _rememberLiveCategory(String? categoryId) async {
    final sourceId = widget.repo.source.id;
    // A >=2 selection is stored with the `multi:` marker in the same single
    // key, so an older build reading it would simply not match a category and
    // fall back to All — and this build reads old plain ids unchanged.
    final stored = _liveFilterIds.length >= 2
        ? '$_kMultiLiveCategoryPrefix'
              '${(_liveFilterIds.toList()..sort()).join(_kLiveCategorySeparator)}'
        : categoryId;
    cacheLiveCategory(sourceId, stored);
    try {
      await const AppSettingsStore().setLiveCategory(sourceId, stored);
    } catch (_) {
      // A convenience record: an unreadable keychain must never fail a category
      // switch, it just means the next launch opens on "All".
    }
  }

  /// Drops a restored category the catalogue no longer offers.
  ///
  /// Two ways a stored id goes stale: the provider renamed or removed the group,
  /// or the user disabled it in the source's category settings. Left alone, the
  /// list would come up filtered to nothing with no row in the sidebar to move
  /// off, and the dropdown would have no matching item. Favorites entries are
  /// checked the same way — the last favorite may have been removed on another
  /// device, and its pseudo-category only exists while favorites do.
  void _dropUnavailableLiveCategory() {
    final available = {
      for (final category in _liveCategoriesForUi) category.id,
    };
    if (_liveFilterIds.isNotEmpty) {
      // A provider may have renamed or dropped a group since the selection was
      // remembered. Drop the dead ids; one survivor collapses back to the
      // ordinary single filter, none falls back to All.
      _liveFilterIds.removeWhere((id) => !available.contains(id));
      if (_liveFilterIds.length >= 2) {
        setState(() => _categoryId = null);
        unawaited(_rememberLiveCategory(null));
        return;
      }
      final collapsed = _liveFilterIds.length == 1
          ? _liveFilterIds.single
          : null;
      setState(() => _categoryId = collapsed);
      if (collapsed != null) {
        _focus.syncCategorySelection(collapsed);
      } else {
        _focus.resetChannelSelection();
        _focus.clampSelection();
      }
      unawaited(_rememberLiveCategory(collapsed));
      return;
    }
    final remembered = _categoryId;
    if (remembered == null) return;
    if (available.contains(remembered)) {
      // The filter was restored from the cache before the catalogue arrived, so
      // the sidebar cursor has never been told about it.
      _focus.syncCategorySelection(remembered);
      return;
    }
    setState(() => _categoryId = null);
    _focus.resetChannelSelection();
    _focus.clampSelection();
    unawaited(_rememberLiveCategory(null));
  }

  /// Double-Back exit confirmation: the first Back at the top of the ladder
  /// arms this and shows "Press Back again to exit"; a second Back inside the
  /// window actually exits.
  DateTime? _exitArmedAt;
  static const _exitConfirmWindow = Duration(seconds: 2);

  /// Back **leaves**: one press arms the exit confirmation, the next exits.
  ///
  /// It used to peel a ladder — reset the cursor to the first channel, leave the
  /// list for the sidebar, reset the category cursor, out to the search box,
  /// then the tabs — which meant leaving the app from the player took four or
  /// five presses, and two of them (the jump to the first row, the hop into the
  /// search box) looked like unrelated navigation rather than "getting out".
  /// Arrows already move between the sidebar, search and tabs, so Back has one
  /// meaning on this screen now: leave. A text field still owns Back while it is
  /// being edited, and a pushed route (if this screen ever becomes one) still
  /// pops instead of exiting.
  void _handleRootBack(bool didPop, Object? result) {
    if (didPop) return;
    final label = focusRouteKey(FocusManager.instance.primaryFocus);
    // Flutter invokes every registered PopScope when a pop is blocked, so defer
    // entirely to TvTextField's own PopScope while its inner field is actually
    // being edited — it already exits edit mode on Back.
    if (label == 'TvTextField.field') return;

    // This screen is HomeShell's root content (not a pushed route), so there
    // may be nothing to pop to — fall back to the platform default (exit).
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }
    final now = DateTime.now();
    final armed =
        _exitArmedAt != null &&
        now.difference(_exitArmedAt!) <= _exitConfirmWindow;
    if (!armed) {
      _exitArmedAt = now;
      _messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(_l10n.pressBackAgainToExit),
            duration: _exitConfirmWindow,
          ),
        );
      return;
    }
    // Exiting must not leave the preview engine playing behind the launcher
    // (Android's back-exit only moves the task back — the engine would keep
    // its audio running).
    if (_preview.channelId != null || _preview.nativeActive) {
      unawaited(_preview.stop(clearSelection: true));
    }
    if (Platform.isWindows) {
      // `SystemNavigator.pop()` is a no-op on Windows (the engine handles
      // `System.exitApplication`, not `SystemNavigator.pop`), and a plain window
      // close is now intercepted by the close-to-tray policy — so an explicit
      // quit must go through the runner's force-quit path.
      unawaited(exitApp());
    } else {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // The fullscreen flag (`_resolving`) changes through `setState`, so the
    // always-on-top style is re-synced once the frame settles. Guarded inside
    // `_syncAlwaysOnTop`, so the native call fires only when the desired state
    // actually moved.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncAlwaysOnTop());
    // **A messenger scoped to this screen**, not `MaterialApp`'s.
    //
    // The app-level messenger lives *above* the Navigator, so anything it is
    // showing survives a route push and keeps painting over whatever comes
    // next — the Continue-watching "Undo" snackbar was observed sitting on top
    // of fullscreen live TV on an unrelated channel, offering to undo
    // something the user could no longer see. Owning a messenger here puts
    // these snackbars *below* the route that pushes `PlayerScreen`, so opening
    // the player covers them instead of carrying them along, and returning
    // still finds one that hasn't timed out.
    return ScaffoldMessenger(
      key: _messengerKey,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: _handleRootBack,
        child: CallbackShortcuts(
          // **The remote's MENU key and F10 open the profile/settings menu from
          // anywhere in this screen.** The avatar is in the AppBar, and the
          // D-pad only reaches it after walking to the top of the channel list —
          // on a television that is a long scroll for a control used once a
          // session. Anchored under the avatar's corner so it appears where the
          // eye already looks for it.
          bindings: {
            const SingleActivator(LogicalKeyboardKey.contextMenu): () =>
                _openProfileMenuFromShortcut(),
            const SingleActivator(LogicalKeyboardKey.f10): () =>
                _openProfileMenuFromShortcut(),
          },
          child: Scaffold(
            appBar: AppBar(
              title: Text(widget.repo.source.name),
              leading:
                  (widget.onChangeProfile != null ||
                      widget.onProfileSettings != null)
                  ? ProfileAvatarButton(
                      profileName: widget.profileName,
                      colorIndex: widget.profileColorIndex,
                      onChangeProfile: widget.onChangeProfile,
                      onProfileSettings: widget.onProfileSettings,
                      onSettings: widget.onSettings,
                    )
                  : null,
              // Group the actions so D-pad traversal treats them as one cluster (reached
              // by going up to the bar), rather than the toolbar's "right" jumping
              // straight to the rightmost icon.
              //
              // The wrapper also gives the cluster a **way back down**: the body is
              // its own traversal group, so a Down pressed here would otherwise find
              // nothing below and leave the remote stuck on the AppBar.
              actions: [
                Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (node, event) {
                    final key = event.logicalKey;
                    if (key != LogicalKeyboardKey.arrowDown) {
                      return KeyEventResult.ignored;
                    }
                    if (event is KeyUpEvent) return KeyEventResult.handled;
                    // Down from the action row lands on the content-kind tabs
                    // (Live / Movies / Series) when they are drawn. Only a
                    // hidden tab row (one section enabled) falls through to
                    // the search row beneath it.
                    if (_visibleTabs.length > 1) {
                      _tabFocusNodes[_tab]?.requestFocus();
                    } else if (_tab == ContentKind.live) {
                      _focus.focusSearch();
                    } else if (_mediaSearchFocusNode.context != null) {
                      _mediaSearchFocusNode.requestFocus();
                    } else {
                      FocusScope.of(
                        context,
                      ).focusInDirection(TraversalDirection.down);
                    }
                    return KeyEventResult.handled;
                  },
                  child: FocusTraversalGroup(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_tab == ContentKind.live &&
                            _previousPlayedLiveChannelId != null)
                          AppBarAction(
                            label: l10n.appBarLastChannel,
                            icon: Icons.swap_horiz_rounded,
                            onPressed: _zapToPreviousChannel,
                          ),
                        if (widget.onManageSources != null)
                          AppBarAction(
                            label: l10n.sourcesTitle,
                            icon: Icons.dns_outlined,
                            focusNode: _appBarFocusNode,
                            onPressed: () => unawaited(
                              _withPreviewPaused(
                                () async => widget.onManageSources?.call(),
                              ),
                            ),
                          ),
                        AppBarAction(
                          label: l10n.diagnosticsTitle,
                          icon: Icons.bug_report_outlined,
                          // Without a wired Sources action this is the first
                          // button of the row, so it is what "up to the AppBar"
                          // means there (the profile avatar is inside a
                          // PopupMenuButton, which takes no external node).
                          focusNode: widget.onManageSources == null
                              ? _appBarFocusNode
                              : null,
                          onPressed: () => unawaited(
                            _withPreviewPaused(() async {
                              if (!context.mounted) return;
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => DiagnosticsScreen(
                                    database: widget.repo.db,
                                    sourceId: widget.repo.source.id,
                                    onReingest: () =>
                                        _loadLive(forceRefresh: true),
                                  ),
                                ),
                              );
                            }),
                          ),
                        ),
                        AppBarAction(
                          label: l10n.appBarHelp,
                          tooltip: l10n.helpTitle,
                          icon: Icons.help_outline,
                          onPressed: () => unawaited(
                            _withPreviewPaused(() async {
                              if (!context.mounted) return;
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const LegalScreen(),
                                ),
                              );
                            }),
                          ),
                        ),
                        ListenableBuilder(
                          listenable: _dataListenable,
                          builder: (context, _) => AppBarAction(
                            label: l10n.appBarRefresh,
                            tooltip: l10n.refreshFromSource,
                            icon: Icons.refresh,
                            onPressed:
                                _live.loading ||
                                    (_tab != ContentKind.live &&
                                        _media(_tab).loading)
                                ? null
                                : () => _tab == ContentKind.live
                                      ? _loadLive(forceRefresh: true)
                                      : _loadMediaTab(_tab, forceRefresh: true),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
                  ),
                ),
              ],
              bottom: _resolving
                  ? const PreferredSize(
                      preferredSize: Size.fromHeight(2),
                      child: LinearProgressIndicator(minHeight: 2),
                    )
                  : null,
            ),
            // Keep D-pad traversal within the body (tabs → toolbar → list) instead of
            // arrowing sideways into the AppBar's action cluster.
            //
            // Edge-to-edge (targetSdk 35+): SafeArea shrinks the body's constraints,
            // so the live list's Expanded viewport ends above/beside the system bar.
            // That is what keeps LiveFocusCoordinator._reveal correct — it scrolls a
            // selected row to `viewportDimension`, so the viewport itself must
            // exclude the inset or the selected row lands underneath the bar.
            // Insets are zero on Android TV, so this is a no-op there.
            body: SafeArea(
              top: false,
              child: FocusTraversalGroup(
                child: Column(
                  children: [
                    // One section left means no choice to make: the row would be
                    // a single chip that can only restate what is already on
                    // screen, so it is not drawn at all.
                    if (_visibleTabs.length > 1)
                      ChannelContentTabs(
                        value: _tab,
                        onChanged: _selectTab,
                        focusNodes: _tabFocusNodes,
                        kinds: _visibleTabs,
                      ),
                    // Toolbar + status line read the data controllers (loading /
                    // enrich / category state) but not the preview, so preview ticks
                    // never rebuild them.
                    ListenableBuilder(
                      listenable: _dataListenable,
                      builder: (context, _) => _buildToolbarAndStatus(context),
                    ),
                    Expanded(
                      child: ListenableBuilder(
                        listenable: _bodyListenable,
                        builder: (context, _) => _buildBody(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _mediaActionControl(ContentKind kind) {
    final l10n = _l10n;
    final enrich = !widget.repo.canEnrichMetadata
        ? null
        : ChannelToolbarIconButton(
            tooltip: _media(kind).enriching
                ? l10n.mediaCancelMetadataRefresh
                : l10n.mediaRefreshDisplayedMetadata,
            busy: _media(kind).enriching,
            icon: _media(kind).enriching
                ? Icons.stop_rounded
                : Icons.auto_awesome_outlined,
            onPressed: _media(kind).loading || _media(kind).searching
                ? null
                : _media(kind).enriching
                ? _media(kind).cancelEnrich
                : () => _media(kind).enrichVisible(_visibleMedia(kind)),
          );
    if (kind != ContentKind.movie) return enrich;
    final controller = _media(kind);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ChannelToolbarIconButton(
          tooltip: l10n.mediaJumpToFirstUnwatched,
          icon: Icons.my_location_rounded,
          onPressed: () => _jumpToFirstUnwatched(kind),
        ),
        const SizedBox(width: 8),
        ChannelToolbarIconButton(
          tooltip: controller.hideWatched
              ? l10n.mediaShowWatchedMovies
              : l10n.mediaHideWatchedMovies,
          icon: Icons.visibility_off_outlined,
          selected: controller.hideWatched,
          onPressed: () => _toggleHideWatched(kind),
        ),
        if (enrich != null) ...[const SizedBox(width: 8), enrich],
      ],
    );
  }

  Widget _buildToolbarAndStatus(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ChannelToolbar(
          searchController: _searchController,
          query: _query,
          hintText: _tab == ContentKind.live
              ? l10n.searchChannels
              : _tab == ContentKind.movie
              ? l10n.searchMovies
              : l10n.searchSeries,
          onQueryChanged: _setQuery,
          onClearQuery: () {
            _searchController.clear();
            _setQuery('');
          },
          searchCellFocusNode: _tab == ContentKind.live
              ? _focus.searchCellFocusNode
              : _mediaSearchFocusNode,
          onSearchCellKeyEvent: _tab == ContentKind.live
              ? _focus.handleSearchCellKey
              : _handleMediaSearchKey,
          categoryControl:
              (_tab == ContentKind.live &&
                  isWideLayout(MediaQuery.sizeOf(context)))
              ? null
              : (_tab == ContentKind.live
                    ? ChannelCategoryMultiPicker(
                        categories: _liveCategoriesForUi,
                        selectedCategoryId: _categoryId,
                        selectedCategoryIds: _liveFilterIds,
                        favoritesCategoryId: kFavoritesCategoryId,
                        onApply: (ids, {exclusive}) {
                          if (exclusive != null) {
                            _selectCategory(exclusive);
                          } else {
                            _applyLiveSelection(ids);
                          }
                        },
                      )
                    : MediaCategoryDropdown(
                        categories: _mediaCategoriesForUi(_tab),
                        value: _media(_tab).categoryId,
                        onChanged: (v) {
                          final kind = _tab;
                          _loadMediaTab(
                            kind,
                            category: v,
                            switchCategory: true,
                          );
                          _scrollToTop();
                          if (_query.trim().length >= 2) {
                            _searchTimer?.cancel();
                            _searchTimer = Timer(
                              const Duration(milliseconds: 250),
                              () => _media(kind).search(_query.trim()),
                            );
                          }
                        },
                      )),
          actionControl: _tab == ContentKind.live
              ? ChannelToolbarIconButton(
                  tooltip: l10n.epgTitle,
                  busy: false,
                  icon: Icons.calendar_view_day_rounded,
                  // Open the guide on the row the cursor is on, not the top of
                  // the list. The cross-source Favorites view is excluded: its
                  // ids belong to other providers while the grid lists the
                  // active source's channels.
                  onPressed: () => unawaited(
                    _openEpgGrid(
                      initialChannelId:
                          _categoryId == kAllSourcesFavoritesCategoryId
                          ? null
                          : _focus.selectedChannelId,
                    ),
                  ),
                )
              : _mediaActionControl(_tab),
          // Live rows have no release date to sort by, so this is VOD-only.
          sortControl: _tab == ContentKind.live
              ? null
              : MediaSortDropdown(
                  value: _media(_tab).sort,
                  onChanged: (sort) => _setMediaSort(_tab, sort),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              _statusText(
                l10n,
                _tab == ContentKind.live ? _visible.length : 0,
              ),
              style: const TextStyle(color: AppColors.textLo, fontSize: 12),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    final visible = _tab == ContentKind.live ? _visible : const <Channel>[];
    return _tab == ContentKind.live
        ? _withDigitEntryChip(_buildLiveBody(visible))
        : MediaTabView(
            kind: _tab,
            visible: _visibleMedia(_tab),
            snapshot: _media(_tab).snapshot,
            loading: _media(_tab).loading,
            loadingMore: _media(_tab).loadingMore,
            error: _media(_tab).error,
            awaitingCategory: _media(_tab).awaitingCategory,
            showingSearch: _query.trim().length >= 2,
            categoryFilterActive: _media(_tab).categoryId != null,
            hideWatched: _media(_tab).hideWatched,
            onShowWatched: _tab == ContentKind.movie
                ? () => _showWatchedMedia(_tab)
                : null,
            lastPlayedId: _media(_tab).lastPlayedId,
            jumpTargetId: _mediaJumpTargets[_tab],
            jumpTargetIndex: _mediaJumpTargetIndexes[_tab],
            jumpFocusNode: _mediaJumpTargets[_tab] == null
                ? null
                : _mediaJumpFocusFor(_tab),
            onJumpRevealed: (screen) => _mediaJumpRevealed(_tab, screen),
            scrollController: _media(_tab).scrollController,
            firstFocusNode: _media(_tab).firstFocusNode,
            displayPages: isTelevision
                ? (_mediaDisplayPages[_tab] ?? 1)
                : kAllMediaPages,
            minShown: _media(_tab).shownCountFloor,
            onShown: (count) => _onMediaWindowShown(_tab, count),
            isFavorite: (id) => _isFavorite(_tab, id),
            onOpenMedia: _openMedia,
            onLoadMore: () => _mediaLoadMore(_tab),
            onRetry: () => _loadMediaTab(_tab, forceRefresh: true),
            resumeProgress: _media(_tab).resumeProgress,
            continueWatching: _media(_tab).continueWatching,
            onResume: (item) =>
                _playMedia(item, siblings: _movieSiblings(item)),
            onRemoveContinueWatching: (entry) =>
                _media(_tab).removeFromContinueWatching(entry),
            onRestoreContinueWatching: (entry) =>
                _media(_tab).restoreContinueWatching(entry),
          );
  }

  /// Overlays the digit-entry chip while the user types a channel number (see
  /// [LiveFocusCoordinator.numberEntry]). The chip is the shared
  /// [ChannelNumberChip] the fullscreen player draws too — the digits on one
  /// line, the channel they resolve to on the second, `No Data Found` when
  /// nothing does.
  ///
  /// [body] is passed through as the builder's `child`, so typing digits
  /// repaints the chip only — never the channel list underneath it.
  Widget _withDigitEntryChip(Widget body) {
    return ListenableBuilder(
      listenable: _focus.digitEntry,
      child: body,
      builder: (context, child) {
        if (!_focus.numberEntry.isActive) return child!;
        return Stack(
          children: [
            child!,
            Positioned(
              top: 8,
              right: 16,
              child: ChannelNumberChip(
                digits: _focus.digitBuffer,
                matchLabel: _focus.digitMatchLabel,
                matched: _focus.digitMatch != null,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLiveBody(List<Channel> visible) {
    final crossSourceView = _categoryId == kAllSourcesFavoritesCategoryId;
    // Row heights can change under a selection that never moved — see
    // [_resyncLiveRowLayout]. Checked here because this is the one place that
    // knows the geometry the list is about to be built with.
    _resyncLiveRowLayout();
    return CallbackShortcuts(
      // A remote's dedicated channel rocker, bound on the list the same way the
      // player's native policy binds it: `CHANNEL_UP` is the next channel down
      // the list, `CHANNEL_DOWN` the previous one, both wrapping. A `Shortcuts`
      // ancestor of the rows sees these after the focused row declines them.
      bindings: {
        const SingleActivator(LogicalKeyboardKey.channelUp): () =>
            _stepChannel(1),
        const SingleActivator(LogicalKeyboardKey.channelDown): () =>
            _stepChannel(-1),
        // Some remotes report the channel rocker as media next/previous.
        const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () =>
            _stepChannel(1),
        const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): () =>
            _stepChannel(-1),
      },
      child: LiveTabView(
        loading: _live.loading,
        error: _live.error,
        onRetry: () => _loadLive(forceRefresh: true),
        visible: visible,
        searchActive: _query.trim().length >= 2,
        // Only the cross-source view labels its rows; elsewhere every row belongs
        // to the active source and the chip would say the same thing on all of
        // them.
        sourceLabelFor: _categoryId == kAllSourcesFavoritesCategoryId
            ? (channel) => _crossSourceFavoriteFor(channel)?.sourceLabel
            : null,
        // Resolved inside the preview pane's own rebuild: on a TV remote the
        // panel follows the channel cursor, and the cursor now moves without
        // rebuilding this method.
        resolvePreviewChannel: () => _resolvePreviewChannel(visible),
        // These maps are the *active* source's, keyed by channel id — which a
        // foreign row can collide with, so the cross-source view must never be
        // handed them. Its own guide arrives through `epgFor` below, keyed by
        // (source, channel), where there is no collision to have.
        //
        // Gated on the *same* predicate as the row extent, not a parallel test —
        // `LiveTabView` asserts that its `itemExtent` matches the layout it
        // computes from `showsEpg`, so these must be incapable of drifting apart
        // rather than merely agreeing today.
        now: crossSourceView || !_liveRowsShowEpg ? const {} : _live.now,
        next: crossSourceView || !_liveRowsShowEpg ? const {} : _live.next,
        showsEpg: _liveRowsShowEpg,
        epgFor: crossSourceView ? _crossSourceEpgFor : null,
        deliberate: _deliberatePreview,
        resolving: _resolving,
        scrollController: _scrollController,
        categoryScrollController: _categoryScrollController,
        focus: _focus,
        channelRowExtent: _liveChannelRowExtent(),
        rowLayout: _liveRowLayout,
        categoryRowExtent: _liveCategoryRowExtent(),
        lastPlayedChannelId: _lastPlayedLiveChannelId,
        previewChannelId: _preview.channelId,
        // Source-aware, for the cross-source view: two providers can both carry
        // a channel with this id, and only one of them is previewing.
        // A stopped preview (e.g. after leaving for the sources screen when the
        // repository was rebuilt) keeps its `channelId` but has nothing on screen
        // — the panel and the row must read that as "not previewing" and fall
        // back to the channel's logo rather than a black box under a badge.
        isPreviewingRow: (c) => _isPreviewing(c) && _preview.previewLive,
        // In the cross-source view a row's favorite state belongs to *its* source,
        // not the active one. Reading it from `FavoritesController` (keyed to the
        // active source) drew every foreign row with an empty star, and toggling
        // wrote a phantom favorite under the wrong source id — which the delta
        // push would then have sent to the cloud.
        isFavorite: crossSourceView
            ? (id) => true
            : (id) => _isFavorite(ContentKind.live, id),
        onToggleFavorite: crossSourceView
            ? (id) => unawaited(_unfavoriteCrossSourceRow(id))
            : (id) => _toggleFavorite(ContentKind.live, id),
        onPlayChannel: _play,
        onPreviewChannel: (channel) => unawaited(_showPreviewSheet(channel)),
        onCatchup: _showCatchupSheet,
        categories: _liveCategoriesForUi,
        selectedCategoryId: _categoryId,
        selectedCategoryIds: _liveFilterIds,
        onCategorySelected: _toggleLiveCategory,
        onCategoryOnly: (id) => _selectCategory(id),
        previewVideoBuilder: () => PreviewVideo(preview: _preview),
        previewLoading: _preview.loading,
        previewError: _preview.error,
      ),
    );
  }

  String _statusText(AppLocalizations l10n, int visibleLiveCount) {
    if (_tab == ContentKind.live) {
      return _live.loading ? '' : _statusLine(l10n, visibleLiveCount);
    }
    if (_media(_tab).loading) return '';
    if (_media(_tab).searching) return l10n.mediaSearchingProvider;
    if (_media(_tab).enriching) {
      final progress = _media(_tab).enrichmentProgress;
      if (progress != null) {
        return l10n.mediaRefreshingProgress(
          _fmt(progress.done),
          _fmt(progress.total),
        );
      }
      return l10n.mediaRefreshing;
    }
    if (_media(_tab).awaitingCategory) return '';
    return _mediaStatusLine(l10n, _tab, _visibleMedia(_tab).length);
  }

  /// The channel the live preview panel should show: on a TV remote it follows
  /// D-pad focus (last focused), on desktop the auto-preview selection; falls
  /// back to the last-played channel and finally the first visible one.
  Channel? _resolvePreviewChannel(List<Channel> visible) {
    if (visible.isEmpty) return null;
    final crossSourceView = _categoryId == kAllSourcesFavoritesCategoryId;
    // In the cross-source view the rows are not the active source's catalog, so
    // `_channelsById` cannot find them — it would miss every foreign row and
    // fall through to `visible.first`, leaving the panel pointed at whatever
    // happens to be at the top. The favorites list is small enough to scan, and
    // [preferSourceId] breaks the tie when two providers share an id.
    Channel? byId(String? id, {String? preferSourceId}) {
      if (id == null) return null;
      if (!crossSourceView) return _channelsById[id];
      Channel? sameIdOtherSource;
      for (final item in _globalFavorites.items) {
        if (item.channel.id != id) continue;
        if (preferSourceId == null || item.sourceId == preferSourceId) {
          return item.channel;
        }
        sameIdOtherSource ??= item.channel;
      }
      return sameIdOtherSource;
    }

    final previewSourceId = _preview.previewSourceId;
    if (_deliberatePreview) {
      // When a preview is actively running (or loading), lock the panel to
      // that channel.  D-pad focus moves away without disrupting it.
      final previewActive = _preview.stream != null || _preview.loading;
      return byId(
            previewActive ? _preview.channelId : null,
            preferSourceId: previewSourceId,
          ) ??
          byId(_focus.selectedChannelId) ??
          byId(_preview.channelId, preferSourceId: previewSourceId) ??
          byId(_lastPlayedLiveChannelId) ??
          visible.first;
    }
    return byId(_preview.channelId, preferSourceId: previewSourceId) ??
        byId(_lastPlayedLiveChannelId) ??
        visible.first;
  }
}

/// Bridges [LiveZapController] to the channel list's own per-source plumbing.
///
/// It exists as a seam rather than the state implementing [ZapCatalog]
/// directly so the controller can be unit-tested with a fake — instantiating
/// this screen needs a live media_kit engine, which a Windows dev box hasn't
/// got, and the zap rules are far too load-bearing to be pinned only by a
/// suite that silently skips (CLAUDE.md, "Testing notes").
///
/// Every method routes through the **owning** source of the entry it is given,
/// never the active one: the cross-source Favorites view puts two providers'
/// channels in one zap range, and resolving, favouriting or framing one
/// against the wrong provider is silent and wrong rather than noisy.
class _ChannelListZapCatalog implements ZapCatalog {
  _ChannelListZapCatalog(this._screen);

  final _ChannelListScreenState _screen;

  bool _isActiveSource(ZapEntry entry) =>
      entry.sourceId == _screen.widget.repo.source.id;

  @override
  Future<StreamInfo> resolve(ZapEntry entry) =>
      _screen._repoFor(entry.config).resolve(entry.channel);

  @override
  ({Programme? now, Programme? next}) epgFor(ZapEntry entry) => _screen._epgFor(
    entry.channel,
    foreign: !_isActiveSource(entry),
    sourceId: entry.sourceId,
  );

  @override
  bool isFavorite(ZapEntry entry) {
    if (_isActiveSource(entry)) {
      return _screen._isFavorite(ContentKind.live, entry.channelId);
    }
    // `FavoritesController` holds only the active source's ids, so a foreign
    // row is answered from the cross-source list instead.
    return _screen._globalFavorites.items.any(
      (item) =>
          item.sourceId == entry.sourceId && item.channel.id == entry.channelId,
    );
  }

  @override
  Future<void> setFavorite(ZapEntry entry, bool value) => _isActiveSource(entry)
      ? _screen._setLiveFavorite(entry.channelId, value)
      : _screen._setForeignFavorite(entry.sourceId, entry.channelId, value);

  @override
  String? aspectLabelFor(ZapEntry entry) =>
      _screen._aspectLabelFor(entry.config, entry.channelId);

  @override
  bool aspectPinnedFor(ZapEntry entry) =>
      _screen._aspectPinnedFor(entry.config, entry.channelId);

  @override
  Future<void> persistAspect(ZapEntry entry, String label) async =>
      _screen._persistGlobalAspect(label);

  @override
  Future<void> persistAspectPin(ZapEntry entry, String? label) =>
      _screen._persistAspectPin(entry.config, entry.channelId, label);

  @override
  BufferPreset bufferPresetFor(ZapEntry entry) =>
      bufferPresetFromName(entry.config.bufferPresetName);

  @override
  ChannelDwell dwellFor(ZapEntry entry) =>
      channelDwellFromSeconds(entry.config.channelDwellSeconds);

  @override
  Future<void> persistDwell(ZapEntry entry, ChannelDwell dwell) =>
      _screen._persistChannelDwell(entry.config, dwell);

  @override
  void log(String note) => DiagnosticsLog.instance.add('library', note);

  // ── Quick list (Phase 6) ─────────────────────────────────────────────────

  /// Whether this session launched from the cross-source Favorites view.
  ///
  /// Read from the *screen*, not the entries: scanning a lazily wrapped
  /// 250k-channel range to count distinct source ids would materialise the
  /// whole thing, which is exactly what `zapEntriesOf` exists to avoid.
  bool get _crossSourceRange =>
      _screen._categoryId == kAllSourcesFavoritesCategoryId;

  @override
  Future<List<ZapCategoryRow>> quickListCategories() async {
    // **The cross-source Favorites range has no provider categories**, so its
    // top mode lists the thing its rows actually differ by: the source that
    // owns them. Grouping by source is derived entirely from the rows already
    // in hand (no query, no provider round trip), it is the only grouping the
    // view itself draws (the per-row source chip), and narrowing to one
    // provider's favorites is a range a user can plausibly want. Offering the
    // *active* source's categories here would be incoherent — most rows in
    // the range don't belong to it.
    if (_crossSourceRange) {
      final labels = <String, String>{};
      for (final item in _screen._globalFavorites.items) {
        labels.putIfAbsent(item.sourceId, () => item.sourceLabel);
      }
      return [
        ZapCategoryRow(
          id: '',
          title: _screen._l10n.categoriesFavoritesAllSources,
        ),
        for (final entry in labels.entries)
          ZapCategoryRow(
            id: '$_kZapSourcePrefix${entry.key}',
            title: entry.value,
          ),
      ];
    }
    final union = _screen._liveFilterIds.length >= 2;
    return [
      ZapCategoryRow(id: '', title: _screen._l10n.categoriesAllChannels),
      // The **union** the session is walking gets a row of its own. Without it
      // the categories mode opened with "All channels" highlighted (the union's
      // id was `''`), and picking anything re-ranged away from the several
      // categories the user had chosen in the list — the report was exactly
      // that: no row for "several categories", selection on All.
      if (union)
        ZapCategoryRow(
          id: multiLiveCategoryId(_screen._liveFilterIds),
          title: _screen._multiCategoryTitle(),
        ),
      for (final category in _screen._liveCategoriesForUi)
        ZapCategoryRow(id: category.id, title: category.title),
    ];
  }

  @override
  Future<List<ZapEntry>> quickListChannels(ZapCategoryRow category) async {
    final id = category.id;
    // The union row re-ranges the session to the same set the list is drawing:
    // the provider categories it names, in catalog order, minus the ones the
    // user disabled — exactly what [_liveChannelsForCategory] would do for a
    // single id.
    if (id.startsWith(kMultiLiveCategoryPrefix)) {
      final wanted = multiLiveCategoryIds(id).toSet();
      final hidden = _screen._hiddenCategories(ContentKind.live);
      return zapEntriesOf(
        _screen._live.channels
            .where(
              (channel) =>
                  wanted.contains(channel.categoryId) &&
                  !hidden.contains(channel.categoryId),
            )
            .toList(growable: false),
        config: _screen.widget.config,
        sourceName: _screen.widget.repo.source.name,
      );
    }
    if (id.startsWith(_kZapSourcePrefix) ||
        id == kAllSourcesFavoritesCategoryId ||
        (_crossSourceRange && id.isEmpty)) {
      final wanted = id.startsWith(_kZapSourcePrefix)
          ? id.substring(_kZapSourcePrefix.length)
          : null;
      return [
        for (final item in _screen._globalFavorites.items)
          if (wanted == null || item.sourceId == wanted)
            ZapEntry(
              channel: item.channel,
              config: item.config,
              sourceName: item.sourceLabel,
            ),
      ];
    }
    return zapEntriesOf(
      _screen._liveChannelsForCategory(id.isEmpty ? null : id),
      config: _screen.widget.config,
      sourceName: _screen.widget.repo.source.name,
    );
  }

  @override
  Future<List<Programme>> quickListSchedule(ZapEntry entry) {
    // Today, local midnight to midnight. Bounded on purpose: the mode stack
    // has no day rung, a day is ~30 rows a D-pad can walk end to end, and the
    // deeper archive is still one `CatchupSheet` away in the channel list.
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final repo = _screen._repoFor(entry.config);
    return repo.db.programmesForChannel(
      repo.source.id,
      entry.channelId,
      from: start,
      to: start.add(const Duration(days: 1)),
    );
  }
}

/// Prefix marking a quick-list category row that stands for a *source* rather
/// than a provider category — the cross-source Favorites range's top mode.
/// A provider category id could in principle collide with any literal, so the
/// prefix is only ever produced and consumed inside
/// [_ChannelListZapCatalog], and only for a range that has no provider
/// categories at all.
const String _kZapSourcePrefix = 'zapsrc:';

/// The tab category a zap range's id maps back to, when a player session ends.
///
/// The quick list speaks the zap range's vocabulary: `''` is its "everything"
/// row, a provider category id is itself, a `multi:<ids>` row is the live tab's
/// union filter (restored through the multi-select path by the caller), and a
/// `zapsrc:<id>` row is one source inside the cross-source Favorites view. The
/// tab's own filter has no per-source favorites entry, so a source row lands on
/// the whole cross-source view - the widest thing that still draws the channel.
/// `null` is "All channels".
///
/// Pure and top-level so the mapping is pinned by a unit test: getting it wrong
/// sends the user back to a group their channel is not in.
String? liveTabCategoryForZapRange(String id) {
  if (id.isEmpty) return null;
  return id.startsWith(_kZapSourcePrefix) ? kAllSourcesFavoritesCategoryId : id;
}

/// Window title composed like the channel-list rows: a provider-assigned
/// channel number first when one exists, then the name (and an optional
/// programme title suffix for catch-up entries).
String _channelTitleLabel(Channel channel, [String? suffix]) {
  final base = channel.number == null
      ? channel.name
      : '${channel.number} - ${channel.name}';
  return (suffix == null || suffix.isEmpty) ? base : '$base · $suffix';
}
