// In-player live channel zapping: the Dart-authoritative state machine behind
// Up/Down channel changes, the "last channel" toggle, channel-number entry and
// (from Phase 6) the quick list.
//
// **Dart owns the list, the cursor and the decision; the surfaces own only
// input and pixels.** The launch list's ordering rules live nowhere else — the
// category filter, the catalog ordering favourites derive
// (`screens/favorites_order.dart`), and the cross-source Favorites view whose
// every row carries its *own* `SourceConfig` and therefore its own repository,
// EPG, buffering and favourites store. Re-deriving any of that in Kotlin, C++
// and Lua would be three more places for it to drift, and the failure mode is
// not a cosmetic one: it is playing provider B's channel through provider A's
// resolve. See docs/player.md "Live zapping".

import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../sources/source_config.dart';
import 'buffer_preset.dart';
import 'auto_switch.dart';
import 'channel_dwell.dart';
import 'channel_number_entry.dart';
import 'tray.dart';
import 'zap_command.dart';
import 'zap_quick_list.dart';

/// How long the cursor must rest before the settled channel is resolved and
/// played.
///
/// This is what makes a *held* Up key cost one `create_link` instead of one per
/// channel passed — which on a single-connection Stalker portal is the
/// difference between zapping and a token storm. The banner updates
/// immediately on every press regardless; only playback waits.
const Duration kZapSettleDelay = Duration(milliseconds: 600);

/// How long a transient banner note ("No channel 123", a failed zap) stays up.
const Duration kZapMessageDuration = Duration(milliseconds: 1500);

/// One row of the zap range: a channel plus the source that owns it.
///
/// The config, not just an id, because *everything* per-channel is per-owning-
/// source — the repository that resolves it, its buffering preset, its stored
/// aspect mode, and which favourites store its star writes to. A cross-source
/// favourite carries a different one from the active source's.
@immutable
class ZapEntry {
  final Channel channel;
  final SourceConfig config;

  /// The owning source's *display* name — the player's source badge. Passed in
  /// rather than derived, because the active source's is `repo.source.name`
  /// (which a `SourceConfig` alone cannot produce without building a provider
  /// client) while a cross-source row's is its label.
  final String sourceName;

  const ZapEntry({
    required this.channel,
    required this.config,
    required this.sourceName,
  });

  String get sourceId => config.id;
  String get channelId => channel.id;
  String get name => channel.name;
  int? get number => channel.number;

  @override
  bool operator ==(Object other) =>
      other is ZapEntry &&
      other.channel.id == channel.id &&
      other.config.id == config.id;

  @override
  int get hashCode => Object.hash(channel.id, config.id);
}

/// Everything [LiveZapController] needs from the host screen, as an interface
/// so the controller can be unit-tested with no widget tree, no repository and
/// **no libmpv** — the last one is not optional, since a Windows dev box has
/// none and the suites that need one silently skip (CLAUDE.md, "Testing
/// notes").
abstract class ZapCatalog {
  /// Resolve [entry] through its *owning* source's repository. Called at play
  /// time only, never ahead — Stalker `create_link` locators are single-use.
  Future<StreamInfo> resolve(ZapEntry entry);

  /// The now/next snapshot for [entry], from the owning source's guide.
  ({Programme? now, Programme? next}) epgFor(ZapEntry entry);

  bool isFavorite(ZapEntry entry);
  Future<void> setFavorite(ZapEntry entry, bool value);

  /// The aspect framing of [entry]: its own pin when it has one, else the
  /// device-wide mode. [persistAspect] writes the global choice;
  /// [persistAspectPin] writes (or clears, with null) the channel's pin.
  String? aspectLabelFor(ZapEntry entry);
  bool aspectPinnedFor(ZapEntry entry);
  Future<void> persistAspect(ZapEntry entry, String label);
  Future<void> persistAspectPin(ZapEntry entry, String? label);

  /// The buffering preset of [entry]'s owning source.
  BufferPreset bufferPresetFor(ZapEntry entry);

  /// How long the auto-switch mode rests on [entry]'s owning source.
  ///
  /// Per **owning** source, exactly like [bufferPresetFor] and the aspect mode:
  /// a cross-source favourite carries a different one from the active source's,
  /// and a zap that crosses sources therefore brings that source's pace with it
  /// rather than staying on whichever source the session happened to open on.
  ChannelDwell dwellFor(ZapEntry entry);

  /// Writes a pace chosen **inside the player** onto [entry]'s owning source.
  ///
  /// The same per-owning-source rule as [persistAspect]: a cross-source
  /// favourite's provider keeps its own pace. Called after the session has
  /// already adopted the new period, so a failed write costs persistence, not
  /// the setting the user just made — the controller logs it and plays on.
  Future<void> persistDwell(ZapEntry entry, ChannelDwell dwell);

  /// A credential-free diagnostics note. Implementations route it to
  /// `DiagnosticsLog`; **never** pass a locator, a header or a logo URL.
  void log(String note);

  // ── Quick list (Phase 6) ─────────────────────────────────────────────────
  //
  // Three reads and nothing else. The controller never learns *how* a range
  // is shaped — whether these rows came from one provider's category list or
  // from the cross-source Favorites view grouped by owning source is entirely
  // the host's business, exactly as it already is for the launch range.

  /// The quick list's top mode: the categories this session's launch range
  /// can be re-ranged to, in catalog order, led by the range's "everything"
  /// row (id `''`).
  Future<List<ZapCategoryRow>> quickListCategories();

  /// The channels of [category] as a **fresh zap range**, in catalog order.
  /// An empty answer is refused by the controller rather than applied — a
  /// session with no entries has no channel to be on.
  Future<List<ZapEntry>> quickListChannels(ZapCategoryRow category);

  /// [entry]'s cached guide for **today** (local midnight to midnight), in
  /// start order. Empty when the source has no guide for it.
  Future<List<Programme>> quickListSchedule(ZapEntry entry);
}

/// One row of the quick list's [ZapQuickListMode.categories] mode.
///
/// Deliberately not `Category`: a cross-source Favorites range has no
/// provider categories at all, and its top mode lists *sources* instead (see
/// docs/player.md "The quick list (Phase 6)"). Both shapes are just an
/// id and a title to everything downstream.
@immutable
class ZapCategoryRow {
  const ZapCategoryRow({required this.id, required this.title});

  /// `''` is the mode's "everything" row — "All channels" on a single-source
  /// range, "Favorites · All sources" on the cross-source one. Never a
  /// provider category id.
  final String id;
  final String title;

  @override
  bool operator ==(Object other) =>
      other is ZapCategoryRow && other.id == id && other.title == title;

  @override
  int get hashCode => Object.hash(id, title);
}

/// A zap range as it stood when a channel was played from it.
typedef _ZapRange = ({List<ZapEntry> entries, String categoryId, String label});

/// What one fullscreen session leaves behind for the next one's "last
/// channel" key: the channel it ended on and the channel before that, each
/// with the range it was played from.
///
/// A [LiveZapController] lives exactly as long as its route, so without this
/// the key was dead in every session that hadn't zapped yet — watch A
/// fullscreen, Back to the list, open B fullscreen, and "last channel" did
/// nothing, where a television's recall goes back to A. Opaque on purpose:
/// the host only carries it from [LiveZapController.recall] to the next
/// controller's constructor.
class ZapRecall {
  const ZapRecall._(
    this._ended,
    this._endedRange,
    this._before,
    this._beforeRange,
  );

  final ZapEntry _ended;
  final _ZapRange _endedRange;
  final ZapEntry? _before;
  final _ZapRange? _beforeRange;

  /// The channel the session ended on.
  ZapEntry get ended => _ended;
}

/// The live zap state machine for one fullscreen session.
///
/// Created by `channel_list_screen` when it opens the player, handed to
/// `PlayerScreen` as its `zap` field, and disposed when the route pops. It is
/// the single source of truth for *which live channel the player is on*, which
/// is why `PlayerScreen` reads title / EPG / favourite / aspect / buffering /
/// re-resolve through it rather than from its own immutable widget fields.
class LiveZapController extends ChangeNotifier {
  LiveZapController({
    required List<ZapEntry> entries,
    required int initialIndex,
    required this.catalog,
    String rangeCategoryId = '',
    String? rangeLabel,
    this.l10n,
    ZapRecall? recall,
    this.settleDelay = kZapSettleDelay,
    this.digitCommitDelay = kDigitEntryCommitDelay,
    this.messageDuration = kZapMessageDuration,
    this.autoSwitchTick = kAutoSwitchTick,
    this.random = false,
  }) : // Stored by reference, not copied: a zap range is the whole catalog on
       // an unfiltered source, and `zapEntriesOf` hands over a *lazy* view
       // precisely so a 250k-channel launch doesn't materialise 250k objects
       // before the first frame. Callers pass a snapshot they never mutate.
       _entries = entries,
       assert(entries.isNotEmpty),
       assert(initialIndex >= 0 && initialIndex < entries.length),
       _index = initialIndex,
       _playingIndex = initialIndex,
       _playingEntry = entries[initialIndex],
       _launchEntry = entries[initialIndex],
       _rangeCatId = rangeCategoryId,
       _launchRangeCatId = rangeCategoryId,
       _playingRange = (
         entries: entries,
         categoryId: rangeCategoryId,
         label: rangeLabel ?? l10n?.zapRangeChannels ?? 'Channels',
       ),
       _rangeCatLabel = rangeLabel ?? l10n?.zapRangeChannels ?? 'Channels' {
    // The window can hide to the tray while a live session is up, pausing
    // playback and silencing every input; the countdown must stand down with
    // it (see `_syncAutoSwitch`'s `silenced`). Process-wide notifiers, so the
    // subscription only ever fires on the tray-supporting platform.
    silenceRequest.addListener(_onSilenceRequested);
    resumeRequest.addListener(_onResumeRequested);
    if (recall == null) return;
    // Relaunching the channel the last session ended on: its own "last
    // channel" is the one that session watched before it, or the key would
    // recall the channel already on screen.
    final launch = entries[initialIndex];
    if (recall._ended != launch) {
      _previousEntry = recall._ended;
      _previousRange = recall._endedRange;
    } else if (recall._before != null && recall._before != launch) {
      _previousEntry = recall._before;
      _previousRange = recall._beforeRange;
    }
  }

  final ZapCatalog catalog;
  final Duration settleDelay;

  /// Localized banner/quick-list strings; null keeps the English defaults
  /// (used by unit tests that construct the controller directly).
  final AppLocalizations? l10n;

  /// Idle time before a typed channel number commits itself.
  ///
  /// Defaults to — and is handed to — [numberEntry], which owns the timing for
  /// both surfaces that accept a number; it is injectable only so tests don't
  /// have to wait it out. The *full-length* case has its own, shorter pause
  /// ([ChannelNumberEntry.fullLengthCommitDelay]) and is not routed through
  /// here, because a number that cannot grow any further is a different
  /// gesture from a partial one.
  final Duration digitCommitDelay;
  final Duration messageDuration;

  /// How often the auto-switch countdown repaints. Injectable only so tests
  /// need not wait a real second out.
  final Duration autoSwitchTick;

  /// Whether a channel change picks a **random** channel instead of the next
  /// one — both for a manual zap and for the auto-switch's own tick, which
  /// funnels through [channelUp]. A persisted global preference, loaded at
  /// session open; toggled by Ctrl+R in the player.
  bool random;

  /// Fired when [random] is toggled, so the host can persist the global setting.
  void Function(bool value)? onRandomChanged;

  final Random _rng = Random();

  /// Remaining indices of the current random cycle, or null when no cycle has
  /// been started (random off, the player just opened, or the range replaced).
  ///
  /// The cycle is the **no-repeat** half of random zapping: each pick is drawn
  /// from this bag and removed, so the range is covered once before anything
  /// repeats; an empty bag is refilled from the whole range minus the channel
  /// on screen. Dropped by [toggleRandom] and by a range change, so "stop
  /// zapping or turn random off" always restarts from the full list.
  List<int>? _randomBag;

  /// The auto-switch mode: on/off, the countdown, and the tick that advances
  /// the cursor.
  ///
  /// **Session-scoped and off on open** — an unattended channel walker that
  /// turned itself on would play sound into a room nobody asked to be filled.
  ///
  /// **Its own notifier, deliberately not [notifyListeners].** The zap banner
  /// restarts its own hide timer on every `bannerRevision` bump, so a
  /// one-second countdown routed through here would hold that banner up for as
  /// long as the mode is on. Keeping the two apart is what lets the countdown
  /// move every second while the banner still behaves like a banner; a surface
  /// that shows the mode listens to this one, not to the controller.
  late final AutoSwitch autoSwitch = AutoSwitch(
    dwell: _dwellFor(playing),
    tickInterval: autoSwitchTick,
    onAdvance: channelUp,
  );

  /// **Not final: the quick list can re-range a live session.** Picking a
  /// different category in the quick list replaces the list Up/Down walks —
  /// that is the whole point of offering categories in the player, and the
  /// alternative (a quick list that can only jump inside the launch range)
  /// would make the range a thing the user can never change without leaving
  /// the player. See [applyQuickListCategory].
  List<ZapEntry> _entries;
  int _index;

  /// The playing channel's index in the **current** range, or `-1` when a
  /// re-range left it outside — it is still what is on screen either way,
  /// which is why [_playingEntry] rather than this index is the authority.
  int _playingIndex;
  ZapEntry _playingEntry;

  /// "Last channel" is a *channel*, not an index: a re-range renumbers
  /// everything, and recalling row 7 of a list the user has since replaced
  /// would zap somewhere arbitrary.
  ZapEntry? _previousEntry;

  /// The range each of those two channels was *played from*. A channel picked
  /// through the quick list after a re-range belongs to the new range, while
  /// the channel it replaced belongs to the old one — so "last channel" has to
  /// be able to bring the old range back with it, or it is a dead key after
  /// any cross-category (or cross-source) pick.
  _ZapRange _playingRange;
  _ZapRange? _previousRange;
  final ZapEntry _launchEntry;
  final String _launchRangeCatId;
  String _rangeCatId;
  String _rangeCatLabel;
  int _zapCount = 0;
  bool _disposed = false;

  final ZapDebounce _settleTimer = ZapDebounce();
  Timer? _messageTimer;
  String? _message;
  bool _settling = false;
  bool _settleRunning = false;
  bool _resettleWanted = false;

  /// The window is hidden to the tray while this session is up: playback is
  /// paused on it and no input can reach the player, so the auto-switch
  /// countdown freezes ([AutoSwitchHold.silenced]) instead of reselecting into
  /// a window nobody can see. Raised/cleared by the tray hide events.
  bool _silenced = false;
  List<Channel>? _rangeChannelsCache;

  /// The digit buffer, **the same [ChannelNumberEntry] the live list types
  /// numbers into** — one implementation, so a number means the same thing in
  /// both places, down to the commit timing and the exact-then-prefix match.
  /// The *search space* stays this session's range (see [_rangeChannels]),
  /// which is the one thing the two surfaces deliberately disagree about: the
  /// player must not land on a channel its own cursor cannot step away from.
  ///
  /// It notifies straight into [_notify], so a keystroke reaches the banner and
  /// the surfaces' payloads through the same path every other change does — the
  /// digit readout is not a second, quieter notification system.
  late final ChannelNumberEntry numberEntry = ChannelNumberEntry(
    channels: _rangeChannels,
    commitDelay: digitCommitDelay,
    onCommitted: _onNumberCommitted,
  )..addListener(_notify);

  /// This session's channels, for [ChannelNumberEntry] to match digits against.
  ///
  /// Cached per range, because the chip re-matches on **every keystroke** (that
  /// live match is the point) and a range can be 250k channels: rebuilding the
  /// list per digit would put a 250k-element allocation on a keypress path,
  /// which is the same per-keystroke cost the lazy [zapEntriesOf] range exists
  /// to avoid. Invalidated where the range is replaced, so a re-range can never
  /// match a number against rows this session no longer draws.
  List<Channel> _rangeChannels() =>
      _rangeChannelsCache ??= [for (final entry in _entries) entry.channel];

  /// Single-flight across the zap settle, the reconnect watchdog's re-resolve
  /// and "Go to live" — the Dart mirror of Kotlin's `ResolveGate`, for the
  /// same single-connection reason.
  final ZapResolveGate _gate = ZapResolveGate();

  // ── Wiring from PlayerScreen ───────────────────────────────────────────────

  /// Stop whatever is currently playing, before the next channel is resolved.
  /// Single-connection accounts refuse the new stream while the old one holds
  /// the slot, so this runs *first* and is awaited.
  Future<void> Function()? onStopCurrent;

  /// Play a freshly resolved [StreamInfo] on the surface already in use. The
  /// surface never changes on a zap (docs/player.md "Live zapping").
  Future<void> Function(StreamInfo stream, ZapEntry entry)? onPlay;

  /// Fired once per channel the session actually plays, so the host can note
  /// it as the last-played channel.
  void Function(ZapEntry entry)? onChannelChanged;

  // ── Read-only state ────────────────────────────────────────────────────────

  List<ZapEntry> get entries => _entries;
  int get index => _index;
  int get playingIndex => _playingIndex;

  /// The entry the cursor is on — which is what the banner shows and what the
  /// next settle will play. Between a keypress and the settle this is *ahead*
  /// of what is on screen; that is the point.
  ZapEntry get current => _entries[_index];

  /// The entry that is actually playing right now.
  ZapEntry get playing => _playingEntry;

  ZapEntry get launchEntry => _launchEntry;

  /// The category id the current range reflects (`''` = the range's
  /// "everything" row), and its display title.
  String get rangeCategoryId => _rangeCatId;
  String get rangeLabel => _rangeCatLabel;

  /// Whether the session ended in a different range than it launched in — the
  /// channel list follows it there on return, so the row the session ended on
  /// is actually in the list it restores selection into.
  bool get reRanged => _rangeCatId != _launchRangeCatId;

  /// How many channel changes this session has actually played. Non-zero means
  /// the caller must not resume a preview onto the launch channel on return.
  int get zapCount => _zapCount;
  bool get zapped => _zapCount > 0;

  /// The digits typed so far, and the channel they currently resolve to.
  ///
  /// The match is what the entry chip's second line prints, so a partial number
  /// shows its destination *before* it commits — a jump the user can see and
  /// change their mind about, which is the whole reason the buffer became a
  /// shared object rather than an `int` in a switch.
  String get digitBuffer => numberEntry.digits;
  Channel? get digitMatch => numberEntry.match;
  String get digitMatchLabel => numberEntry.matchLabel;
  String? get message => _message;

  /// True while a settled zap is stopping / resolving / opening. The live
  /// reconnect watchdog must stand down for the duration: the stream it would
  /// be reconnecting is one we deliberately stopped.
  bool get settling => _settling;

  /// Whether the cursor is somewhere the next settle has not caught up with.
  ///
  /// A `playEntry` from outside the range ([playingIndex] `-1`) leaves the
  /// cursor deliberately parked on a row of *this* session's launch snapshot,
  /// not on the playing channel — nothing is pending there, and an index
  /// comparison would report a pending move for the rest of the session and
  /// never stop.
  bool get hasPendingMove {
    if (_settleTimer.pending) return true;
    if (_playingIndex < 0) return false;
    return _index != _playingIndex;
  }

  int _bannerRevision = 0;

  /// Bumped on every notification — the Dart mirror of Kotlin's
  /// `zapBannerAtMs`. The Flutter overlay's banner restarts its own dwell
  /// timer whenever this changes, so a held key keeps the banner up rather
  /// than letting an earlier press's timer expire mid-hold.
  int get bannerRevision => _bannerRevision;

  // ── Presentation, read by PlayerScreen in place of its widget fields ──────

  String get title => playing.name;
  String get sourceName => playing.sourceName;
  int? get channelNumber => playing.number;
  ({Programme? now, Programme? next}) get epg => catalog.epgFor(playing);

  /// The **cursor's** now/next — the guide of the channel a held key has got
  /// to, not the one still on screen. [epg] stays on the playing entry until
  /// the settle catches up; this is what the zap banner shows instead, so a
  /// held key's acknowledgement carries its own guide rather than the
  /// outgoing channel's.
  ({Programme? now, Programme? next}) get cursorEpg => catalog.epgFor(current);
  bool get isFavorite => catalog.isFavorite(playing);
  String? get aspectLabel => catalog.aspectLabelFor(playing);
  bool get aspectPinned => catalog.aspectPinnedFor(playing);
  BufferPreset get bufferPreset => catalog.bufferPresetFor(playing);

  Future<void> setFavorite(bool value) => catalog.setFavorite(playing, value);
  Future<void> persistAspect(String label) =>
      catalog.persistAspect(playing, label);
  Future<void> persistAspectPin(String? label) =>
      catalog.persistAspectPin(playing, label);

  /// Banner payload for the native surfaces (`setZapBanner`). Carries the
  /// **cursor's** channel, not the playing one, because the banner is what
  /// tells the user where a held key has got to. Deliberately no URL, no
  /// headers and no logo beyond the provider-supplied one the row already
  /// draws elsewhere.
  Map<String, Object?> bannerPayload() {
    final entry = current;
    final guide = catalog.epgFor(entry);
    final now = guide.now;
    final next = guide.next;
    return <String, Object?>{
      if (entry.number != null) 'channelNumber': entry.number,
      'channelName': entry.name,
      'sourceName': entry.sourceName,
      if (entry.channel.logo != null) 'logoUrl': entry.channel.logo,
      'digits': numberEntry.digits,
      if (_message != null) 'message': _message,
      'settling': _settling || _settleTimer.pending,
      // Printed, never derived, for the same reason the badges are: five
      // surfaces would otherwise each round the remaining time its own way and
      // disagree by a second. Absent when the mode is off, so a surface that
      // has never heard of the mode reads an absent key as "nothing to draw".
      if (autoSwitch.enabled)
      'autoSwitch': autoSwitchChipLabel(autoSwitch, l10n: l10n),
      // Printed, never derived: the shuffle marker beside the countdown chip,
      // so a surface that has never heard of random zapping reads an absent key
      // as "no marker".
      if (random) 'random': true,
      'position': _index + 1,
      'total': _entries.length,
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

  // ── Input ──────────────────────────────────────────────────────────────────

  /// Applies one member of the shared vocabulary. Returns whether it was
  /// consumed, so a surface can fall through to its ordinary key handling.
  bool handleCommand(ZapCommand command) {
    // The auto-switch mode is claimed **before** the quick list's dispatch,
    // because it is the one command here that is not about navigation: it
    // changes the session's pace, not which row is highlighted, and a list the
    // user is reading should not have the thing it is browsing start walking
    // out from under them. It still cannot *move* a channel while the list is
    // open — the countdown stands down for exactly that — so claiming the
    // toggle is not a way to sneak a switch past the list.
    if (command.kind == ZapCommandKind.autoSwitch) {
      toggleAutoSwitch();
      return true;
    }
    // Random zapping is session pace, not navigation, so it is claimed before
    // the quick list can divert it - the same rule auto-switch follows.
    if (command.kind == ZapCommandKind.random) {
      toggleRandom();
      return true;
    }
    // The auto-switch **pace** is the same kind of thing: it changes how the
    // session runs, not which row is highlighted, so an open list neither
    // diverts it nor is re-ranged by it.
    if (command.kind == ZapCommandKind.dwell) {
      applyDwellSeconds(command.value);
      return true;
    }
    // Entering the list one rung higher is an *entry*, not navigation inside
    // it: claimed here so a second long press re-opens the categories mode
    // instead of being read as a mode-relative key.
    if (command.kind == ZapCommandKind.openCategories) {
      openQuickListCategories();
      return true;
    }
    // **While the quick list is open it owns navigation.** Nothing here can
    // change channel except an explicit OK on a row: a list on screen that
    // the user is reading must not have channels changing behind it, and the
    // dedicated channel keys would otherwise mean one thing on the video and
    // another over the list. They keep their meaning — "the next/previous
    // channel in list order" — applied to the cursor instead of to playback.
    if (_listOpen) return _handleQuickListCommand(command);
    switch (command.kind) {
      case ZapCommandKind.autoSwitch:
        // Claimed above, before [_listOpen] could divert it — unreachable in
        // practice. Present so the vocabulary stays exhaustively matched, which
        // is what makes a *future* command a compile error here rather than a
        // key that silently does nothing. `true`: it is this controller's.
        return true;
      case ZapCommandKind.random:
        // Same: claimed above, before the list could capture it.
        return true;
      case ZapCommandKind.dwell:
      case ZapCommandKind.openCategories:
        // Both claimed above, for the same reason as the two mode toggles.
        return true;
      case ZapCommandKind.channelUp:
        channelUp();
        return true;
      case ZapCommandKind.channelDown:
        channelDown();
        return true;
      case ZapCommandKind.previousChannel:
        previousChannel();
        return true;
      case ZapCommandKind.digit:
        appendDigit(command.value);
        return true;
      case ZapCommandKind.activate:
        // OK commits a pending number early; otherwise it is not ours — the
        // surface's own OK (reveal the chrome) still runs.
        if (numberEntry.digits.isEmpty) return false;
        commitDigits();
        return true;
      case ZapCommandKind.back:
        // Back clears a half-typed number before it means anything else, the
        // same peel-one-rung shape the live tab's Back ladder uses.
        if (numberEntry.digits.isEmpty) return false;
        clearDigits();
        return true;
      case ZapCommandKind.favorite:
        unawaited(setFavorite(command.value == 1));
        return true;
      case ZapCommandKind.openList:
        openQuickList();
        return true;
      case ZapCommandKind.closeList:
        // Closed already: consumed all the same, so a surface's close key is
        // never handed on to mean something else.
        return true;
      case ZapCommandKind.descend:
      case ZapCommandKind.move:
        // Only meaningful over an open list; with none open they are not this
        // controller's keys, so the surface keeps its ordinary behaviour.
        return false;
    }
  }

  bool _handleQuickListCommand(ZapCommand command) {
    switch (command.kind) {
      case ZapCommandKind.autoSwitch:
        // Claimed by [handleCommand] before it got here: the mode belongs to
        // the session, not to the highlighted row, so an open list does not
        // capture it. Unreachable, and `true` if it ever is — see the matching
        // arm there.
        return true;
      case ZapCommandKind.random:
        // Same contract as auto-switch.
        return true;
      case ZapCommandKind.dwell:
      case ZapCommandKind.openCategories:
        // Claimed by [handleCommand] before it got here (pace and entry, not
        // navigation). Unreachable, and `true` if it ever is.
        return true;
      case ZapCommandKind.openList:
        return true;
      case ZapCommandKind.closeList:
        closeQuickList();
        return true;
      case ZapCommandKind.move:
        moveQuickList(command.value);
        return true;
      // The dedicated channel keys move the cursor by one row **in list
      // order** — `channelUp` is "the next channel", which is the next row
      // *down*, exactly as it is for playback (see [channelUp]).
      case ZapCommandKind.channelUp:
        moveQuickList(1);
        return true;
      case ZapCommandKind.channelDown:
        moveQuickList(-1);
        return true;
      case ZapCommandKind.activate:
        if (numberEntry.digits.isNotEmpty) {
          commitDigits();
          return true;
        }
        activateQuickList();
        return true;
      case ZapCommandKind.descend:
        descendQuickList();
        return true;
      case ZapCommandKind.back:
        if (numberEntry.digits.isNotEmpty) {
          clearDigits();
          return true;
        }
        quickListBack();
        return true;
      case ZapCommandKind.digit:
        appendDigit(command.value);
        return true;
      case ZapCommandKind.previousChannel:
        // Consumed and inert: recall is a channel change, and the list is
        // open precisely because the user is choosing one deliberately.
        return true;
      case ZapCommandKind.favorite:
        // Still absolute, still about the **playing** channel — the star on
        // the chrome behind the list, not the row under the cursor.
        unawaited(setFavorite(command.value == 1));
        return true;
    }
  }

  /// Next higher channel: the next row *down* the launch list.
  ///
  /// **Both directions wrap**, unlike the live tab (where Up never wraps
  /// because it escapes to another pane). There is nothing to escape to here,
  /// and a remote that stops dead at the end of the list reads as broken.
  void channelUp() => _moveTo(_nextIndex(1));

  void channelDown() => _moveTo(_nextIndex(-1));

  /// The index [delta] rows away from the cursor — or, when [random] is on, the
  /// next index from this cycle's shuffle bag.
  ///
  /// **Random is a bag, not a die.** Each pick is removed from the bag, so one
  /// cycle visits every channel of the range exactly once before anything
  /// repeats; the bag refills only when it empties. Picking with replacement
  /// (the old behaviour) could show the same channel three times in five
  /// presses while others were never reached. The channel on screen is excluded
  /// whenever a bag is forged, so a pick never reads as a dead key.
  int _nextIndex(int delta) {
    if (_entries.length <= 1) return _index;
    if (!random) {
      return (_index + delta + _entries.length) % _entries.length;
    }
    var bag = _randomBag;
    if (bag == null || bag.isEmpty) {
      bag = _randomBag = _freshRandomBag(
        excluding: {
          _index,
          if (_playingIndex >= 0) _playingIndex,
        },
      );
      catalog.log('zap random cycle rows=${_entries.length}');
      if (bag.isEmpty) return _index;
    }
    return bag.removeLast();
  }

  /// A shuffled list of every index in the range except [excluding].
  ///
  /// Fisher–Yates, so every ordering is equally likely; `Random()` is the
  /// session's own generator ([_rng]).
  List<int> _freshRandomBag({required Set<int> excluding}) {
    final bag = <int>[
      for (var i = 0; i < _entries.length; i++)
        if (!excluding.contains(i)) i,
    ];
    for (var i = bag.length - 1; i > 0; i--) {
      final j = _rng.nextInt(i + 1);
      final swap = bag[i];
      bag[i] = bag[j];
      bag[j] = swap;
    }
    return bag;
  }

  /// Toggles random zapping, persists through [onRandomChanged], and reports
  /// the new state in the banner's transient-message slot.
  bool toggleRandom() {
    random = !random;
    // The cycle is scoped to "random is on in this player": enabling starts a
    // fresh bag (forged on the first pick), disabling throws the progress away
    // so the next enable starts from the full range again.
    _randomBag = null;
    _showMessage(
      random
          ? (l10n?.zapRandomOn ?? 'Random zapping on')
          : (l10n?.zapRandomOff ?? 'Random zapping off'),
    );
    onRandomChanged?.call(random);
    _notify();
    return random;
  }

  /// The pace the session is actually running at.
  ///
  /// Read from the auto-switch timer, not from the playing entry's config: a
  /// source change adopts its entry's dwell into the timer, so the timer is
  /// the one value that is true of the channel on screen *right now*.
  ChannelDwell get dwell => autoSwitch.period;

  /// Paces chosen **in this session**, per source id.
  ///
  /// The host writes a choice to the source row, but the `ZapEntry.config`
  /// objects this controller already holds were built before that write, so a
  /// plain re-read would hand back the old number on the next channel change.
  /// Session-scoped and per source exactly like the stored setting, so a
  /// cross-source zap still brings *that* source's pace.
  final Map<String, ChannelDwell> _dwellBySource = {};

  ChannelDwell _dwellFor(ZapEntry entry) =>
      _dwellBySource[entry.sourceId] ?? catalog.dwellFor(entry);

  /// The same pace in seconds — the unit the native surfaces' menu speaks.
  int get dwellSeconds => dwell.seconds;

  /// Applies a pace chosen on a native surface, whose menu sends seconds.
  ///
  /// A number off the ladder is **refused**, not clamped: the surfaces draw
  /// their menu from [ChannelDwell.values] (pushed on `setZapModes`), so an
  /// unknown value means a stale or foreign sender, and silently picking a
  /// nearby pace would change a setting nobody chose.
  void applyDwellSeconds(int seconds) {
    final dwell = channelDwellFromSeconds(seconds);
    if (dwell.seconds != seconds) return;
    unawaited(setDwell(dwell));
  }

  /// Sets the auto-switch pace for this session and stores it on the playing
  /// channel's **owning** source.
  ///
  /// The running timer is what makes the change immediate: `adoptDwell`
  /// restarts the current countdown with the new period, so a user who picks
  /// 30 s while the countdown was 2 s from firing gets 30 s, not a switch.
  Future<void> setDwell(ChannelDwell dwell) async {
    final changed = autoSwitch.period != dwell;
    // Remembered per source for the rest of the session, and *before* the
    // persist: the zap-entry configs this controller hands around were built
    // before the write, so `_syncAutoSwitch` on the next channel change would
    // otherwise re-adopt the old pace out of a stale config and silently undo
    // a choice the store already holds.
    _dwellBySource[_playingEntry.sourceId] = dwell;
    autoSwitch.adoptDwell(dwell);
    if (changed) {
      _showMessage(
        l10n?.zapAutoSwitchEvery(dwell.seconds) ??
            'Auto-switch every ${dwell.seconds}s',
      );
    }
    _notify();
    try {
      await catalog.persistDwell(_playingEntry, dwell);
    } catch (error) {
      // The session already runs at the new pace; a failed write only means
      // the next session opens on the old one.
      catalog.log('zap dwell persist failed: ${error.runtimeType}');
    }
  }

  /// What this session hands the next one for its "last channel" key — read
  /// by the host when the route pops.
  ZapRecall get recall =>
      ZapRecall._(_playingEntry, _playingRange, _previousEntry, _previousRange);

  /// Classic "last channel" recall. No-op until two channels have played —
  /// counting the ones earlier sessions played ([ZapRecall]).
  ///
  /// When the quick list has since re-ranged away from the previous channel,
  /// the recall **brings its range back with it** — the range that channel was
  /// played from, not a widened one — so Up/Down afterwards walk the list the
  /// user was in when they last watched it. That is the only way a pick from
  /// another category (or, on the cross-source Favorites range, another
  /// source) can be undone with the key built for undoing it.
  void previousChannel() {
    final target = _previousEntry;
    if (target == null) return;
    final index = _indexOfEntry(target);
    if (index >= 0) {
      if (index != _index) _moveTo(index);
      return;
    }
    final range = _previousRange;
    if (range == null || identical(range.entries, _entries)) return;
    final restored = _indexIn(range.entries, target);
    if (restored < 0) return;
    _entries = range.entries;
    _randomBag = null;
    _rangeCatId = range.categoryId;
    _rangeCatLabel = range.label;
    _playingIndex = _indexOfEntry(_playingEntry);
    _channelCursor = restored;
    catalog.log(
      'zap previous re-range category=${range.label} rows=${range.entries.length}',
    );
    // The cursor index belonged to the range just replaced, so it is
    // compared against nothing: always move.
    _moveTo(restored);
  }

  void appendDigit(int digit) {
    if (digit < 0 || digit > 9) return;
    // A new digit retires a stale banner note ("Couldn't play …", a failed
    // zap); the entry knows nothing of the banner, so this is ours to clear.
    // The notify is the entry's own — it is a ChangeNotifier and listens in.
    _clearMessage();
    numberEntry.appendDigit(digit);
  }

  /// Jumps to the channel whose [Channel.number] matches the buffer.
  ///
  /// The matching itself — and the pre-commit chip that shows where the digits
  /// are headed — belongs to [numberEntry], the same object the live list types
  /// into, so a number means the same thing in both places down to the commit
  /// timing. What is *this* controller's is what committing means.
  ///
  /// The search is **the zap range only** — the list Up/Down walks. Falling
  /// back to the whole source would land the player on a channel the cursor
  /// can't then step away from, and a cross-source launch list has no single
  /// "whole source" to fall back to.
  void commitDigits() => numberEntry.commit();

  void clearDigits() => numberEntry.clear();

  /// A committed number, resolved to a row of this session's range.
  ///
  /// With the quick list open a typed number **moves the cursor**, it does not
  /// zap: the list is on screen so the user can see and confirm what they
  /// picked, and jumping playback out from under an open list is the one thing
  /// the list exists to avoid. Only the channels mode can act on a channel
  /// number at all; in the other two the commit is simply inert.
  ///
  /// A miss never reaches here — [ChannelNumberEntry] clears the buffer and
  /// fires nothing, leaving the answer to the chip's own `No Data Found`, which
  /// is what the user has been watching the whole time they typed.
  void _onNumberCommitted(Channel target) {
    // Identity, not `channel.id`: the rows here span sources, and two providers
    // can both call a channel "12". A row that is not *this* object is not a
    // row this session can play, so fail closed rather than guess a source.
    final row = _entries.indexWhere(
      (entry) => identical(entry.channel, target),
    );
    if (row < 0) {
      _notify();
      return;
    }
    if (_listOpen) {
      if (_listMode == ZapQuickListMode.channels) {
        _setQuickListCursor(row);
      }
      return;
    }
    if (row == _index) {
      _notify();
      return;
    }
    // A typed number is a deliberate, specific destination — there is no scan
    // to coalesce, so it commits at once rather than waiting out the settle.
    _moveTo(row, immediate: true);
  }

  /// Commits a pending cursor move now (used by OK and by teardown paths that
  /// must not leave a half-applied zap behind).
  void commitPendingMove() => _settleTimer.flush();

  /// Plays a channel the **host** chose — a number typed in the live list, which
  /// need not be in this session's range at all (the list is filtered, paged and
  /// cross-source; the launch snapshot is none of those).
  ///
  /// This is the single door for that, and it goes through the settle rather
  /// than around it on purpose: the stop-before-resolve order that a
  /// single-connection account enforces, the resolve gate, the settle coalescing
  /// and the watchdog's stand-down all live there. A host path that called
  /// `onPlay` itself would skip the first of those — which is exactly the
  /// double-connection bug the settle exists to prevent — and would leave
  /// [playing], and with it the banner, the quick list's marker and every native
  /// surface, describing a different channel than the one on screen.
  ///
  /// Inside the range this is a plain zap, so the cursor follows: Up/Down
  /// continues from the channel the user jumped to rather than from wherever
  /// it was. Outside it the cursor is left parked — it is this session's launch
  /// range, not a mirror of the host's list, and claiming a position in it would
  /// be a lie the next Up key would act on.
  Future<void> playEntry(ZapEntry entry) async {
    // `==`, not `identical`: a launch range materialises a fresh ZapEntry per
    // index (see zapEntriesOf), so identity would never hold even for the
    // channel on screen — and the pair identity it does compare is exactly the
    // `(channel.id, config.id)` that keeps two providers' "12" apart.
    if (_disposed || entry == _playingEntry) return;
    final index = _indexOfEntry(entry);
    if (index >= 0) {
      // Awaited, unlike every other immediate move: the caller named a
      // destination, so its future must not complete while a stale channel is
      // still on screen.
      await _moveTo(index, immediate: true);
      return;
    }
    _hostTarget = entry;
    _clearMessage();
    _settleTimer.cancel();
    await _settle();
  }

  // ── Quick list (Phase 6) ───────────────────────────────────────────────
  //
  // A **mode stack** over one list widget, not a three-column panel:
  // categories → channels → one channel's schedule for today. Right/OK
  // descends, Left/Back ascends, Back at the top closes. The cursor is a
  // plain integer per mode and rows are never focus targets, which is the
  // same selection model the live tab and the EPG grid use and for the same
  // reason (docs/tv-navigation.md) — an off-screen row in a lazily built list
  // cannot be focused, and this list is routinely 250k rows long.

  bool _listOpen = false;
  ZapQuickListMode _listMode = ZapQuickListMode.channels;

  /// Monotonic, bumped by every mode change, open and close. A fetch that
  /// comes back against a stale generation is dropped — the same
  /// generation-guard rule `MediaTabController`/`LiveController` follow
  /// (CLAUDE.md, "Async publishes are generation-guarded").
  int _listGeneration = 0;
  bool _listLoading = false;
  String? _listEmptyLabel;

  List<ZapCategoryRow> _categories = const [];
  int _categoryCursor = 0;

  /// The channels mode's cursor is an index into [_entries] — the live zap
  /// range itself, never a copy of it.
  int _channelCursor = 0;

  ZapEntry? _scheduleEntry;
  List<Programme> _schedule = const [];
  int _scheduleCursor = 0;

  ({ZapEntry entry, Programme programme})? _pendingCatchup;

  /// Asks the host to end the fullscreen session. Wired by `PlayerScreen` to
  /// its own back action, and used for exactly one thing: leaving live for
  /// catch-up (see [pendingCatchup]).
  void Function()? onExitRequested;

  bool get quickListOpen => _listOpen;
  ZapQuickListMode get quickListMode => _listMode;

  /// Set when OK landed on a **past** programme of an archive channel. The
  /// host reads it after its route pops and opens catch-up through its own
  /// existing path.
  ///
  /// Catch-up deliberately does **not** play in place. It is VOD-shaped — a
  /// seek bar, no live reconnect watchdog, its own iOS engine key, no zap
  /// range — so playing it on the live route would mean reconfiguring the
  /// watchdog, the overlay, the dynamic-range escalation and the native
  /// surface mid-session, which is the "the surface never changes on a zap"
  /// invariant stood on its head. Ending the session and reopening through
  /// the channel list's shipped `_playCatchup` costs one route transition and
  /// reuses a path that already works on every platform.
  ({ZapEntry entry, Programme programme})? get pendingCatchup =>
      _pendingCatchup;

  /// Opens on the **channels** mode, cursor on the channel actually playing.
  ///
  /// Channels rather than categories because that is the rung the user wants
  /// nine times out of ten, and because it is the only one that needs no
  /// fetch at all — the range is already in hand, so the list draws on the
  /// same frame as the keypress.
  ///
  /// [categories] opens one rung higher instead (a long press on the
  /// channel-list button): the categories arrive from a fetch, so the list
  /// draws its spinner first, and the cursor lands on the range's current
  /// category once they do.
  void openQuickList({bool categories = false}) {
    if (_listOpen) {
      if (categories && _listMode != ZapQuickListMode.categories) {
        unawaited(_openCategories());
      }
      return;
    }
    _listOpen = true;
    _listGeneration++;
    _listLoading = false;
    _listEmptyLabel = null;
    _listMode = ZapQuickListMode.channels;
    _channelCursor = _playingIndex >= 0 ? _playingIndex : _index;
    // The list owns navigation while it is up, so the countdown freezes rather
    // than running on behind it.
    _syncAutoSwitch();
    _notify();
    if (categories) unawaited(_openCategories());
  }

  /// The long press on a surface's channel-list button: the same list, opened
  /// on its categories rung with the current category preselected.
  void openQuickListCategories() => openQuickList(categories: true);

  void closeQuickList() {
    if (!_listOpen) return;
    _listOpen = false;
    // Bumped so a fetch still in flight can never publish into a closed list
    // (or, worse, into the next one the user opens).
    _listGeneration++;
    _listLoading = false;
    _listEmptyLabel = null;
    _scheduleEntry = null;
    _schedule = const [];
    // Resume where the countdown was frozen, not from a fresh full period: a
    // list the user opened and closed should cost them no time.
    _syncAutoSwitch();
    _notify();
  }

  /// One rung up the stack; at the top it closes.
  void quickListBack() {
    if (!_listOpen) return;
    switch (_listMode) {
      case ZapQuickListMode.schedule:
        _listGeneration++;
        _listLoading = false;
        _listEmptyLabel = null;
        _scheduleEntry = null;
        _schedule = const [];
        _listMode = ZapQuickListMode.channels;
        _notify();
      case ZapQuickListMode.channels:
        unawaited(_openCategories());
      case ZapQuickListMode.categories:
        closeQuickList();
    }
  }

  /// One rung down the stack. OK and Right agree everywhere except the
  /// channels mode, where OK *plays* and Right opens the schedule.
  void descendQuickList() {
    if (!_listOpen) return;
    switch (_listMode) {
      case ZapQuickListMode.categories:
        activateQuickList();
      case ZapQuickListMode.channels:
        if (_entries.isEmpty) return;
        unawaited(_openSchedule(_entries[_channelCursor]));
      case ZapQuickListMode.schedule:
        activateQuickList();
    }
  }

  /// Moves the cursor by [delta] rows, **clamped, never wrapped**.
  ///
  /// Unlike the player's Up/Down (which wrap, because there is nothing to
  /// escape to on a bare video — docs/tv-navigation.md "In-player
  /// navigation"), a list on screen has visible ends, and `zap:move` carries
  /// an arbitrary signed delta so a page key can move by a screenful: wrapping
  /// a 250k-row list on a PageDown would be a jump the user cannot undo by
  /// pressing the opposite key.
  void moveQuickList(int delta) {
    if (!_listOpen || delta == 0) return;
    _setQuickListCursor(_quickListCursor + delta);
  }

  void _setQuickListCursor(int target) {
    final total = _quickListTotal;
    if (total == 0) return;
    final clamped = target < 0
        ? 0
        : target > total - 1
        ? total - 1
        : target;
    if (clamped == _quickListCursor) return;
    switch (_listMode) {
      case ZapQuickListMode.categories:
        _categoryCursor = clamped;
      case ZapQuickListMode.channels:
        _channelCursor = clamped;
      case ZapQuickListMode.schedule:
        _scheduleCursor = clamped;
    }
    _notify();
  }

  /// OK on the selected row.
  void activateQuickList() {
    if (!_listOpen || _listLoading) return;
    switch (_listMode) {
      case ZapQuickListMode.categories:
        if (_categories.isEmpty) return;
        unawaited(applyQuickListCategory(_categories[_categoryCursor]));
      case ZapQuickListMode.channels:
        if (_entries.isEmpty) return;
        final target = _channelCursor;
        closeQuickList();
        // A deliberate, specific destination, exactly like a typed channel
        // number: it commits at once rather than waiting out the settle
        // window, which exists to coalesce a *scan*.
        _moveTo(target, immediate: true);
      case ZapQuickListMode.schedule:
        _activateScheduleRow();
    }
  }

  void _activateScheduleRow() {
    final entry = _scheduleEntry;
    if (entry == null || _schedule.isEmpty) return;
    final programme = _schedule[_scheduleCursor];
    final past = !programme.stop.isAfter(DateTime.now());
    if (past && entry.channel.hasArchive) {
      _pendingCatchup = (entry: entry, programme: programme);
      catalog.log(
        'zap quick list catch-up source=${entry.sourceName} '
        'channel=${entry.name} programme=${programme.title}',
      );
      closeQuickList();
      onExitRequested?.call();
      return;
    }
    // Current or future programme (or a channel with no archive): the only
    // thing there is to play is the channel, live.
    final index = _indexOfEntry(entry);
    closeQuickList();
    if (index < 0) return;
    _moveTo(index, immediate: true);
  }

  /// Re-ranges the session to [category] and drops back into the channels
  /// mode on it.
  ///
  /// **This changes the Up/Down range too, deliberately.** The quick list is
  /// the only way to change the range without leaving the player, and a list
  /// that could move the cursor somewhere Up/Down then refuses to follow
  /// would be two cursors over two different lists — the exact
  /// "which list am I in" confusion the single selection model exists to
  /// avoid. An **empty** category is refused instead of applied: a session
  /// with no entries has no channel to be on, and the range the user can
  /// still see is better than none.
  Future<void> applyQuickListCategory(ZapCategoryRow category) async {
    final generation = ++_listGeneration;
    _listLoading = true;
    _listEmptyLabel = null;
    _notify();
    List<ZapEntry> rows;
    try {
      rows = await catalog.quickListChannels(category);
    } catch (error) {
      catalog.log('zap quick list channels failed: ${error.runtimeType}');
      rows = const [];
    }
    if (_disposed || generation != _listGeneration) return;
    _listLoading = false;
    if (rows.isEmpty) {
      _showMessage(
        l10n?.zapNoChannelsIn(category.title) ??
            'No channels in ${category.title}',
      );
      return;
    }
    _entries = rows;
    _randomBag = null;
    _rangeChannelsCache = null;
    _rangeCatId = category.id;
    _rangeCatLabel = category.title;
    _playingIndex = _indexOfEntry(_playingEntry);
    _index = _playingIndex >= 0 ? _playingIndex : 0;
    _channelCursor = _index;
    _listMode = ZapQuickListMode.channels;
    // The re-range can leave a single row, which is a hold the mode has to
    // learn about (see [AutoSwitchHold.nothingToSwitch]).
    _syncAutoSwitch();
    catalog.log(
      'zap quick list re-range category=${category.title} rows=${rows.length}',
    );
    _notify();
  }

  Future<void> _openCategories() async {
    final generation = ++_listGeneration;
    _listMode = ZapQuickListMode.categories;
    _listLoading = true;
    _listEmptyLabel = null;
    _notify();
    List<ZapCategoryRow> rows;
    try {
      rows = await catalog.quickListCategories();
    } catch (error) {
      catalog.log('zap quick list categories failed: ${error.runtimeType}');
      rows = const [];
    }
    if (_disposed || generation != _listGeneration) return;
    _categories = rows;
    _listLoading = false;
    _listEmptyLabel = rows.isEmpty
        ? (l10n?.zapNoCategories ?? 'No categories')
        : null;
    final current = rows.indexWhere((row) => row.id == _rangeCatId);
    _categoryCursor = current < 0 ? 0 : current;
    _notify();
  }

  Future<void> _openSchedule(ZapEntry entry) async {
    final generation = ++_listGeneration;
    _listMode = ZapQuickListMode.schedule;
    _scheduleEntry = entry;
    _schedule = const [];
    _scheduleCursor = 0;
    _listLoading = true;
    _listEmptyLabel = null;
    _notify();
    List<Programme> rows;
    try {
      rows = await catalog.quickListSchedule(entry);
    } catch (error) {
      catalog.log('zap quick list schedule failed: ${error.runtimeType}');
      rows = const [];
    }
    if (_disposed || generation != _listGeneration) return;
    _schedule = rows;
    _listLoading = false;
    _listEmptyLabel = rows.isEmpty
        ? (l10n?.zapNoGuideForToday ?? 'No guide for today')
        : null;
    // Opens on what is airing now — the row the user is looking at the video
    // of — falling back to the first of the day.
    final now = DateTime.now();
    final airing = rows.indexWhere(
      (p) => !p.start.isAfter(now) && p.stop.isAfter(now),
    );
    _scheduleCursor = airing < 0 ? 0 : airing;
    _notify();
  }

  int get _quickListTotal => switch (_listMode) {
    ZapQuickListMode.categories => _categories.length,
    ZapQuickListMode.channels => _entries.length,
    ZapQuickListMode.schedule => _schedule.length,
  };

  int get _quickListCursor => switch (_listMode) {
    ZapQuickListMode.categories => _categoryCursor,
    ZapQuickListMode.channels => _channelCursor,
    ZapQuickListMode.schedule => _scheduleCursor,
  };

  /// How many rows the published window carries.
  ///
  /// [kZapWindowRows] is right for a surface that can only *walk* the cursor — a
  /// TV remote, a wheel, PageDown — where 40 is more than a screenful and the
  /// payload stays a few kilobytes. **A touch surface gets the whole range
  /// instead**: a finger scrolls the list itself, and a window cut around the
  /// cursor made it stop dead at the window's edge with hundreds of channels
  /// still below — reported as "the channel list hits a wall". Set by
  /// `channel_list_screen`, which knows whether this device is a handset.
  int windowRows = kZapWindowRows;

  /// The quick list as one immutable snapshot — the Flutter overlay's input
  /// and, through [ZapQuickListState.toPayload], the `setQuickList` wire
  /// payload. Built fresh on read; nothing caches it, because every field is
  /// derived from state the controller already holds.
  ZapQuickListState get quickList {
    if (!_listOpen) return ZapQuickListState.closed;
    final total = _quickListTotal;
    final cursor = total == 0 ? 0 : _quickListCursor;
    final window = windowRows <= 0 ? kZapWindowRows : windowRows;
    final start = zapWindowStart(
      total: total,
      selected: cursor,
      window: window,
    );
    final end = total < start + window ? total : start + window;
    return ZapQuickListState(
      open: true,
      mode: _listMode,
      heading: switch (_listMode) {
        ZapQuickListMode.categories => playing.sourceName,
        ZapQuickListMode.channels => _rangeCatLabel,
        ZapQuickListMode.schedule => _scheduleEntry?.name ?? '',
      },
      rows: [
        for (var i = start; i < end; i++)
          _quickListRow(i, selected: i == cursor),
      ],
      selectedIndex: cursor,
      windowStart: start,
      total: total,
      loading: _listLoading,
      emptyLabel: _listLoading ? null : _listEmptyLabel,
      revision: _bannerRevision,
    );
  }

  /// The `setQuickList` payload. A no-op-shaped `{open: false, …}` while the
  /// list is closed, so a surface always has something to tear down with.
  Map<String, Object?> quickListPayload() => quickList.toPayload();

  ZapQuickListRow _quickListRow(int index, {required bool selected}) {
    switch (_listMode) {
      case ZapQuickListMode.categories:
        final row = _categories[index];
        return ZapQuickListRow(
          index: index,
          id: row.id,
          label: row.title,
          kind: ZapQuickListRowKind.category,
          selected: selected,
          playing: row.id == _rangeCatId,
        );
      case ZapQuickListMode.channels:
        final entry = _entries[index];
        final guide = catalog.epgFor(entry);
        final number = entry.number;
        return ZapQuickListRow(
          index: index,
          id: entry.channelId,
          label: number == null ? entry.name : '$number · ${entry.name}',
          kind: ZapQuickListRowKind.channel,
          // The now-playing line the design asks for, falling back to the
          // owning source — which on a cross-source Favorites range is the
          // one thing that tells two identically named rows apart.
          secondary: guide.now?.title ?? entry.sourceName,
          selected: selected,
          playing: entry == _playingEntry,
        );
      case ZapQuickListMode.schedule:
        final programme = _schedule[index];
        final now = DateTime.now();
        final past = !programme.stop.isAfter(now);
        final live = !programme.start.isAfter(now) && !past;
        final archive = past && (_scheduleEntry?.channel.hasArchive ?? false);
        return ZapQuickListRow(
          index: index,
          id: '${programme.start.millisecondsSinceEpoch}',
          label: programme.title,
          kind: ZapQuickListRowKind.programme,
          secondary: zapTimeRangeLabel(programme.start, programme.stop),
          badge: live
              ? (l10n?.zapOnNow ?? 'ON NOW')
              : archive
              ? (l10n?.zapCatchup ?? 'CATCH-UP')
              : null,
          selected: selected,
          archive: archive,
          past: past,
          live: live,
        );
    }
  }

  /// Index of [entry] in the current range, or -1. O(n) and deliberately only
  /// called on a re-range or a recall — the lazy range materialises a
  /// `ZapEntry` per probe, so this must never reach a per-keypress path.
  int _indexOfEntry(ZapEntry entry) => _indexIn(_entries, entry);

  static int _indexIn(List<ZapEntry> entries, ZapEntry entry) {
    for (var i = 0; i < entries.length; i++) {
      if (entries[i] == entry) return i;
    }
    return -1;
  }

  // ── Resolve ────────────────────────────────────────────────────────────────

  /// Re-resolves the channel **currently playing** — this is what
  /// `PlayerScreen.resolveAgain` becomes once zapping exists, so the reconnect
  /// watchdog and "Go to live" act on the channel on screen rather than the
  /// one the route was launched with.
  ///
  /// Returns null when a zap owns the round trip, which the caller already
  /// treats as "keep the locator we have" (`_freshLiveStream`).
  Future<StreamInfo?> resolveCurrent() async {
    if (_settleRunning) return null;
    final token = _gate.begin();
    if (token == null) return null;
    try {
      final stream = await catalog.resolve(playing);
      if (!_gate.settle(token)) return null;
      return stream;
    } catch (_) {
      _gate.settle(token);
      rethrow;
    }
  }

  // ── Internals ──────────────────────────────────────────────────────────────

  /// A host-driven channel change waiting to be played, set by [playEntry] for
  /// a row outside this session's range and consumed by the next [_settle].
  /// Any cursor move supersedes it — a decision the user made with the D-pad
  /// outranks a number the host asked for a moment earlier.
  ZapEntry? _hostTarget;

  /// Moves the cursor to [target] and plays it. An **immediate** move returns
  /// the settle itself, so a caller that has to report a named destination as
  /// played — [playEntry] — completes only once it is actually on screen; a
  /// held-key or list move returns null and settles on the timer as before.
  Future<void>? _moveTo(int target, {bool immediate = false}) {
    if (_disposed) return null;
    _hostTarget = null;
    _index = target;
    _clearMessage();
    // Any channel change — a held key, a list OK, a typed number, or the
    // auto-switch's own tick — restarts the countdown from a full period. This
    // is the whole difference between auto-switch being a background feature
    // and it being a fight: a user who zaps by hand gets a full period to look
    // at what they chose instead of being pulled off it a moment later.
    autoSwitch.restart();
    _syncAutoSwitch();
    _notify();
    if (immediate) {
      _settleTimer.cancel();
      return _settle();
    }
    _settleTimer.schedule(settleDelay, () => unawaited(_settle()));
    return null;
  }

  /// Re-reads the world the countdown has to stand down for, and hands the
  /// playing entry's owning source its pace.
  ///
  /// Called from every state change the mode cares about rather than having
  /// the mode watch the controller: each of these is the controller's own state
  /// and there is exactly one of each, so a second subscription would be a
  /// second place for the rules to live.
  void _syncAutoSwitch() {
    if (_disposed) return;
    autoSwitch
      ..adoptDwell(_dwellFor(playing))
      ..sync(
        settling: _settling,
        quickListOpen: _listOpen,
        entryCount: _entries.length,
        silenced: _silenced,
      );
  }

  /// The `zap:auto` command. Flips the mode and says which way it went, in the
  /// banner's own transient-message slot — every surface already prints that,
  /// so the acknowledgement costs no new plumbing and reads the same everywhere.
  ///
  /// Returns true when the mode actually turned **on**, which is the one half a
  /// surface might want to know (to start a pulse, say); the off direction is
  /// the ordinary case.
  bool toggleAutoSwitch() {
    if (_disposed) return false;
    final on = autoSwitch.toggle();
    final period = autoSwitch.period.seconds;
    _showMessage(
      on
          ? (l10n?.zapAutoSwitchOn(period) ?? 'Auto-switch on · ${period}s')
          : (l10n?.zapAutoSwitchOff ?? 'Auto-switch off'),
    );
    _syncAutoSwitch();
    return on;
  }

  Future<void> _settle() async {
    if (_disposed) return;
    if (_settleRunning) {
      // A resolve is already in flight. Coalesce rather than starting a second
      // one: provider accounts are single-connection, and the loop below
      // re-reads the cursor when it finishes.
      _resettleWanted = true;
      return;
    }
    _settleRunning = true;
    _setSettling(true);
    try {
      do {
        _resettleWanted = false;
        // A host play names its own row, so it is consumed here: the loop below
        // re-reads the cursor on every pass, and a row that is not in the range
        // has no index for it to read.
        final host = _hostTarget;
        _hostTarget = null;
        final list = _entries;
        final target = host == null ? _index : _indexOfEntry(host);
        final entry = host ?? list[target];
        // Only the cursor may already be where it is headed: a host play
        // targets a row the cursor is not on by construction (that is why it
        // exists), so it must not be short-circuited as "already there".
        if (host == null && target == _playingIndex) break;
        // The list this index belongs to, captured with it: the quick list
        // can re-range the session while a settle is in flight, and `target`
        // then means a different row (or none) in the new range.
        final range = (
          entries: _entries,
          categoryId: _rangeCatId,
          label: _rangeCatLabel,
        );
        // A reconnect re-resolve in flight describes the channel we are
        // leaving; discard its outcome rather than let it reload behind us.
        // (The HTTP call itself can't be cancelled — the same tolerance
        // Kotlin's `ResolveGate` timeout path already has.)
        _gate.abandon();
        final token = _gate.begin();
        catalog.log(
          'zap settle source=${entry.sourceName} channel=${entry.name} '
          'id=${entry.channelId}',
        );
        StreamInfo? stream;
        Object? failure;
        try {
          // Stop first: the old stream holds the account's one connection, and
          // a single-connection portal refuses the new create_link while it
          // does.
          await onStopCurrent?.call();
          stream = await catalog.resolve(entry);
        } catch (error) {
          failure = error;
        }
        if (token != null && !_gate.settle(token)) {
          // Superseded while we were away — the newer settle owns the outcome.
          continue;
        }
        if (_disposed) return;
        if (stream == null) {
          catalog.log('zap failed channel=${entry.name} id=${entry.channelId}');
          await _revertFailedZap(entry, failure);
          continue;
        }
        _previousEntry = _playingEntry;
        _previousRange = _playingRange;
        _playingRange = range;
        // `_playingEntry` is the authority; the index is only re-derived —
        // at O(n), and only on the rare re-range-during-settle race — when
        // the range moved under us. Getting it wrong would draw the
        // "playing" marker on the wrong quick-list row and open the list on
        // it.
        _playingIndex = identical(list, _entries)
            ? target
            : _indexOfEntry(entry);
        _playingEntry = entry;
        // The random cycle spends whatever actually reached the screen — a
        // random pick, a quick-list row, a typed number, a restored channel.
        // Removing the *playing* entry rather than the picked index keeps the
        // bag honest across a manual jump; a re-ranged list invalidates the
        // indices wholesale, so the cycle starts over instead of drawing from
        // a stale one.
        if (_randomBag != null) {
          if (identical(list, _entries)) {
            _randomBag!.remove(_playingIndex);
          } else {
            _randomBag = null;
          }
        }
        _zapCount++;
        onChannelChanged?.call(entry);
        await onPlay?.call(stream, entry);
      } while (_resettleWanted && !_disposed);
    } finally {
      _settleRunning = false;
      _setSettling(false);
    }
  }

  /// A failed zap has already stopped the previous stream, so reporting is not
  /// enough — the channel the user was watching has to be brought back.
  Future<void> _revertFailedZap(ZapEntry attempted, Object? error) async {
    if (_playingIndex >= 0) _index = _playingIndex;
    _showMessage("Couldn't play ${attempted.name}");
    try {
      final restored = await catalog.resolve(playing);
      if (_disposed) return;
      await onPlay?.call(restored, playing);
    } catch (_) {
      // Nothing left to try: the surface keeps its own error/reconnect
      // handling, which is what a dead stream would have hit anyway.
    }
  }

  void _setSettling(bool value) {
    if (_settling == value) return;
    _settling = value;
    // The countdown stands down for the whole of a settle: a zap is
    // stop → resolve → play, and the portal is single-connection, so switching
    // mid-resolve asks it for a second link before the first is back.
    _syncAutoSwitch();
    _notify();
  }

  /// The runner hid the window to the tray (boss key / close-to-tray).
  void _onSilenceRequested() {
    _setSilenced(true);
  }

  /// The window came back from the tray: unfreeze the frozen countdown rather
  /// than letting it resume from a fresh period, so a hide costs no time.
  void _onResumeRequested() {
    _setSilenced(false);
  }

  void _setSilenced(bool value) {
    if (_silenced == value) return;
    _silenced = value;
    catalog.log('auto-switch silenced=$value');
    _syncAutoSwitch();
  }

  void _showMessage(String text) {
    _message = text;
    _messageTimer?.cancel();
    _messageTimer = Timer(messageDuration, () {
      _messageTimer = null;
      if (_message == null) return;
      _message = null;
      _notify();
    });
    _notify();
  }

  void _clearMessage() {
    _messageTimer?.cancel();
    _messageTimer = null;
    if (_message == null) return;
    _message = null;
  }

  void _notify() {
    if (_disposed) return;
    _bannerRevision++;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    silenceRequest.removeListener(_onSilenceRequested);
    resumeRequest.removeListener(_onResumeRequested);
    _settleTimer.cancel();
    _messageTimer?.cancel();
    _messageTimer = null;
    // The countdown's own periodic timer has to go before the controller's
    // super.dispose, exactly like the digit buffer's listener above: a tick
    // landing after disposal would notify a dead notifier, and a `Timer.periodic`
    // that is merely forgotten keeps the isolate awake forever.
    autoSwitch.dispose();
    onStopCurrent = null;
    onPlay = null;
    onChannelChanged = null;
    onExitRequested = null;
    // The entry is ours (we constructed it), so we dispose it — but the
    // listener has to go first, or a commit landing in the same tick would
    // notify a disposed controller.
    numberEntry
      ..removeListener(_notify)
      ..dispose();
    super.dispose();
  }
}

/// A read-only, **lazily materialised** [ZapEntry] view over a channel list
/// that all belongs to one source — which is every launch range except the
/// cross-source Favorites view.
///
/// The entries are built on access rather than up front because an unfiltered
/// source's zap range is its whole catalog: eagerly wrapping 250k channels
/// would cost several megabytes and a visible pause on a set-top box, at the
/// exact moment the user is waiting for a picture. Lookups are O(1) and the
/// transient entries a scan creates are collected immediately.
List<ZapEntry> zapEntriesOf(
  List<Channel> channels, {
  required SourceConfig config,
  required String sourceName,
}) => _HomogeneousZapEntries(channels, config, sourceName);

class _HomogeneousZapEntries extends ListBase<ZapEntry> {
  _HomogeneousZapEntries(this._channels, this._config, this._sourceName);

  final List<Channel> _channels;
  final SourceConfig _config;
  final String _sourceName;

  @override
  int get length => _channels.length;

  @override
  set length(int value) =>
      throw UnsupportedError('A zap range is a snapshot; it cannot be resized');

  @override
  ZapEntry operator [](int index) => ZapEntry(
    channel: _channels[index],
    config: _config,
    sourceName: _sourceName,
  );

  @override
  void operator []=(int index, ZapEntry value) =>
      throw UnsupportedError('A zap range is a snapshot; it cannot be written');
}
