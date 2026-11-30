import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, KeyUpEvent, LogicalKeyboardKey;

import '../player/channel_number_entry.dart';
import '../sources/source.dart';
import '../widgets/routed_focus_node.dart';
import 'live_row_layout.dart';

/// Which live region currently owns the D-pad.
enum LiveFocusRegion { none, channels, categories, previewControls, search }

/// Which column of the selected channel row the D-pad cursor occupies: the
/// row **body** (OK plays) or the trailing **favorite** star (OK toggles).
/// Right enters the favorite column; Left, every vertical move, and every
/// (re)entry into the channel pane peel it back to the body, so the star
/// column is never sticky across rows.
enum ChannelRowColumn { body, favorite }

/// The live tab's D-pad navigation, as a **selection model** — the same pattern
/// the TV guide ([EpgGridScreen]) uses, and for the same reason.
///
/// The channel list and the category sidebar each have exactly **one** focus
/// node and a **selected index**. Rows are not focus targets: they are plain
/// widgets highlighted at `i == selectedIndex`, and this class drives the scroll
/// itself with exact `itemExtent` math. That kills an entire class of bug the
/// previous per-row-focus design kept producing: an off-screen row in a lazy
/// `ListView` has no context, so `requestFocus` silently no-ops, which forced a
/// *jump-scroll → post-frame requestFocus → re-assert retry* pipeline that key
/// auto-repeat outran, that Flutter's geometry traversal leaked out of, and that
/// stale re-asserts fought. None of that exists any more: selecting row N is a
/// synchronous integer assignment that cannot fail or race.
///
/// **Movement rules** (the contract, deliberately asymmetric):
/// - **Down wraps** at the end of the channel list and of the category list —
///   this is the *only* infinite motion in the tab.
/// - **Up never wraps.** At the first row it *escapes upward*: categories → the
///   search box; channels → the preview controls (wide) or the search box
///   (phone). This is what makes the sidebar escapable — the old design wrapped
///   Up too, so the only ways out were Right or Back ("stuck in the categories").
/// - **Right** first enters the selected channel row's favorite star (the
///   intra-row [ChannelRowColumn]); **Left** peels the star column back to the
///   row body before crossing to the sidebar. Beyond that, Left/Right cross
///   between the panes; every arrow is consumed, so Flutter's geometry
///   traversal never runs inside the live body.
///
/// **Notification granularity.** The coordinator is still the single owner of
/// the selection state, but it publishes it through *narrow* [Listenable]s
/// ([channelSelection], [categorySelection], [previewRegion], [digitEntry]) as
/// well as the aggregate `notifyListeners()`. A D-pad press changes one slice —
/// rebuilding the sidebar, the preview panel and the channel list for every
/// press (and every focus-node notification) was the dominant per-frame cost
/// under key auto-repeat on weak Android TV silicon. Consumers subscribe to the
/// slice they actually draw; see docs/tv-navigation.md.
///
/// Route keys ([RoutedFocusNode.routeKey], read via [focusRouteKey]) still name
/// the regions for the Back ladder — they are release-safe, unlike `debugLabel`.
class LiveFocusCoordinator extends ChangeNotifier {
  /// The channel list's single D-pad node.
  static const channelsLabel = 'live.channels';

  /// The category sidebar's single D-pad node (wide layout only).
  static const categoriesLabel = 'live.categories';

  /// The search box's "OK to edit" cell.
  static const searchCellLabel = 'live.search.cell';

  /// The preview panel's Favorite / Catch-up controls.
  static const previewFavoriteLabel = 'live.preview.favorite';
  static const previewCatchupLabel = 'live.preview.catchup';

  LiveFocusCoordinator({
    required this.scrollController,
    required this.categoryScrollController,
    required this.visibleChannels,
    required this.allChannels,
    required this.orderedCategoryIds,
    required this.channelRowExtent,
    required this.categoryRowExtent,
    this.channelRowLayout,
    required this.isWide,
    required this.isMounted,
    required this.onChannelSelectionChanged,
    required this.onCategoryActivated,
    this.onCategoryToggled,
    this.categoryHoldDelay = const Duration(milliseconds: 500),
    required this.onPlayChannel,
    required this.onToggleFavorite,
    required this.onNumberCommitted,
    required this.onFocusTabs,
    this.reduceMotion = _motionOn,
  }) {
    // The cursor highlight is drawn from each list's `hasFocus`, and a focus
    // change rebuilds nothing on its own — so without this the highlight stayed
    // painted in the channel list after Left/Back moved the D-pad to the
    // categories, and the user couldn't see where they were. Notifying on focus
    // change re-renders the body so the cursor visibly hands over between panes.
    for (final node in [
      channelsFocusNode,
      categoriesFocusNode,
      previewFavoriteFocusNode,
      previewCatchupFocusNode,
      searchCellFocusNode,
    ]) {
      node.addListener(_notify);
    }
    // Each pane's focus node is folded into the slice that *draws* that pane's
    // `hasFocus`, so a handover still repaints both sides (the losing pane's
    // node fires too) without waking the panes that can't have changed.
    channelSelection = Listenable.merge([_channelCursor, channelsFocusNode]);
    categorySelection = Listenable.merge([
      _categoryCursor,
      categoriesFocusNode,
    ]);
    // The wide preview panel follows the channel cursor (it shows the selected
    // channel while no preview is locked in) and owns the Favorite/Catch-up
    // controls — but nothing about *which* list holds the D-pad.
    previewRegion = Listenable.merge([
      _channelCursor,
      previewFavoriteFocusNode,
      previewCatchupFocusNode,
    ]);
    // A digit change is aggregate-visible too, as every other slice is: the
    // buffer going up and coming back down is a change the Back ladder's reads
    // and the screen's own wiring have always seen, and dropping it would make
    // the one pulse invisible to a whole-body listener.
    numberEntry.addListener(_notify);
  }

  // ── Narrow listenables ─────────────────────────────────────────────────────
  // Each mutation pulses its own slice *and* the aggregate `notifyListeners()`,
  // so an existing whole-body listener keeps seeing everything.

  final _CoordinatorSlice _channelCursor = _CoordinatorSlice();
  final _CoordinatorSlice _categoryCursor = _CoordinatorSlice();

  /// Fires when the channel cursor moves (index, id reconciliation, intra-row
  /// [ChannelRowColumn]) or the channel pane gains/loses the D-pad.
  late final Listenable channelSelection;

  /// Fires when the category cursor moves or the sidebar gains/loses the D-pad.
  late final Listenable categorySelection;

  /// Fires when anything the wide preview panel reads changes: the selected
  /// channel and the preview controls' focus.
  late final Listenable previewRegion;

  /// Fires when the remote's digit-entry buffer changes — the digits, the match
  /// the chip names, or the buffer's existence.
  ///
  /// The entry's own [ChangeNotifier] rather than a slice, because the buffer
  /// has a real lifecycle (a timer, a match, an async hand-off to the host) and
  /// duplicating that state in a slice is how the two would drift.
  Listenable get digitEntry => numberEntry;

  void _notifyChannelCursor() {
    _channelCursor.pulse();
    _notify();
  }

  void _notifyCategoryCursor() {
    _categoryCursor.pulse();
    _notify();
  }

  /// The channel list's scroll controller (owned by the screen).
  final ScrollController scrollController;

  /// The category sidebar's scroll controller (owned by the screen).
  final ScrollController categoryScrollController;

  /// The current filtered channel list (the screen's memoized `_visible`).
  final List<Channel> Function() visibleChannels;

  /// **Every** channel a typed number may resolve against — the host's whole
  /// loaded catalog, ignoring the category filter, the hidden categories and
  /// the search query.
  ///
  /// Deliberately not [visibleChannels]. A number is a jump, not a search, and
  /// the user is explicit about where a number lands: resolving against the rows
  /// the current group happens to draw makes the same digits reach different
  /// channels depending on where the user was standing, and makes a channel in
  /// any other group unreachable by number at all. The host keeps the *list*
  /// consistent afterwards (it moves the cursor, and the group if the channel is
  /// not in it) — this list only decides *which* channel was meant.
  final List<Channel> Function() allChannels;

  /// The sidebar in display order; index 0 is always `null` = "All channels".
  final List<String?> Function() orderedCategoryIds;

  /// Uniform row heights — the whole point of the model: index → offset is exact.
  final double Function() channelRowExtent;
  final double Function() categoryRowExtent;

  /// Exact per-row geometry of the channel list. When given, a reveal uses its
  /// offsets (rows can be short or tall individually); when absent the list is
  /// uniform and [channelRowExtent] is used.
  final LiveRowLayout Function()? channelRowLayout;

  /// Wide (TV/desktop two-column) vs narrow (phone). Decides whether the
  /// category sidebar and preview controls exist at all.
  final bool Function() isWide;

  /// Whether the owning State is still mounted (guards post-frame work).
  final bool Function() isMounted;

  /// Selection-follow hook: the screen starts/stops previews and updates the
  /// info panel from this. `focused` is whether the channel region holds the
  /// D-pad (so a desktop auto-preview can be cancelled when it doesn't).
  final void Function(Channel channel, bool focused) onChannelSelectionChanged;

  /// OK on a category row — applies that filter synchronously. The coordinator
  /// then enters the newly filtered channel list when it is non-empty.
  final void Function(String? categoryId) onCategoryActivated;

  /// **Hold** OK on a category row — adds/removes it in the multi-select union
  /// instead of switching to it, and keeps the D-pad in the sidebar.
  ///
  /// The sidebar row is one focus target, so there is nowhere to put a separate
  /// "checkbox" button a remote can reach: a held OK is the multi-select gesture,
  /// exactly like a long press on the phone's category sheet. Without it the only
  /// way to add a second category was to activate one, get thrown into the
  /// channel list, and come back (reported).
  ///
  /// Optional so a host that never wires it keeps the plain "OK switches"
  /// behaviour; every harness in the test suite constructs the coordinator
  /// directly.
  final void Function(String? categoryId)? onCategoryToggled;

  /// How long OK has to be held for [onCategoryToggled] instead of a switch.
  final Duration categoryHoldDelay;

  /// OK on a channel row's body column.
  final void Function(Channel channel) onPlayChannel;

  /// OK on the selected row's favorite column ([ChannelRowColumn.favorite]) —
  /// toggles that channel's favorite state in place.
  final void Function(Channel channel) onToggleFavorite;

  /// A typed number was confirmed (four digits with a match, the commit key, or
  /// the timeout) and resolved to a channel somewhere in [allChannels]. The host
  /// owns what committing means: make the row reachable and select it, and
  /// retarget a running preview if the user is already watching one.
  final void Function(Channel channel) onNumberCommitted;

  /// Escape hatch upward out of the live body (search → the content tabs).
  final VoidCallback onFocusTabs;

  /// The platform's "remove animations" accessibility preference, which this
  /// class cannot read itself (it holds no `BuildContext`, only scroll
  /// controllers). When it reports true, [_reveal] jumps instead of animating —
  /// the same thing `appMotion` does for the widgets that *do* have a context.
  final bool Function() reduceMotion;

  static bool _motionOn() => false;

  final FocusNode channelsFocusNode = RoutedFocusNode(channelsLabel);
  final FocusNode categoriesFocusNode = RoutedFocusNode(categoriesLabel);
  final FocusNode searchCellFocusNode = RoutedFocusNode(searchCellLabel);
  final FocusNode previewFavoriteFocusNode = RoutedFocusNode(
    previewFavoriteLabel,
  );
  final FocusNode previewCatchupFocusNode = RoutedFocusNode(
    previewCatchupLabel,
  );

  /// The D-pad cursor into [visibleChannels].
  int get selectedChannelIndex => _selectedChannelIndex;
  int _selectedChannelIndex = 0;
  String? _selectedChannelId;

  /// The D-pad cursor into [orderedCategoryIds] (0 = "All channels").
  int get selectedCategoryIndex => _selectedCategoryIndex;
  int _selectedCategoryIndex = 0;

  /// The intra-row column the channel cursor sits on (body vs favorite star).
  ChannelRowColumn get channelColumn => _channelColumn;
  ChannelRowColumn _channelColumn = ChannelRowColumn.body;

  /// A held OK on a category row: see [LiveFocusCoordinator.onCategoryToggled].
  Timer? _categoryHoldTimer;
  bool _categoryHoldFired = false;

  bool _disposed = false;

  /// Per-category memory of the row the user was on, so re-entering the channel
  /// pane resumes where they left instead of jumping to the top.
  final Map<String, String> _lastBrowsedByCategory = {};

  // ── Selection ──────────────────────────────────────────────────────────────

  /// The channel under the cursor, or null when the list is empty.
  Channel? get selectedChannel {
    final visible = visibleChannels();
    if (visible.isEmpty) return null;
    final index = _selectedChannelIndex.clamp(0, visible.length - 1);
    return visible[index];
  }

  String? get selectedChannelId => selectedChannel?.id;

  /// The category id under the cursor (null = "All channels").
  String? get selectedCategoryId {
    final ids = orderedCategoryIds();
    if (ids.isEmpty) return null;
    return ids[_selectedCategoryIndex.clamp(0, ids.length - 1)];
  }

  bool get onFirstChannel => _selectedChannelIndex == 0;
  bool get onFirstCategory => _selectedCategoryIndex == 0;

  /// Which region owns the D-pad right now (drives the Back ladder).
  LiveFocusRegion get region {
    if (channelsFocusNode.hasFocus) return LiveFocusRegion.channels;
    if (categoriesFocusNode.hasFocus) return LiveFocusRegion.categories;
    if (previewFavoriteFocusNode.hasFocus || previewCatchupFocusNode.hasFocus) {
      return LiveFocusRegion.previewControls;
    }
    if (searchCellFocusNode.hasFocus) return LiveFocusRegion.search;
    return LiveFocusRegion.none;
  }

  /// Reconcile the cursor after the visible list changes.
  ///
  /// Async refreshes can insert, remove, or reorder rows. Preserve the logical
  /// channel by id when it still exists rather than leaving the same numeric
  /// index pointed at an unrelated row. Explicit search/category changes call
  /// [resetChannelSelection] first, so those still intentionally start at the
  /// top of their new result set.
  void clampSelection() {
    final visible = visibleChannels();
    final rememberedIndex = _selectedChannelId == null
        ? -1
        : visible.indexWhere((channel) => channel.id == _selectedChannelId);
    final maxIndex = visible.isEmpty ? 0 : visible.length - 1;
    final channel = rememberedIndex >= 0
        ? rememberedIndex
        : _selectedChannelIndex.clamp(0, maxIndex);
    final ids = orderedCategoryIds();
    final maxCategory = ids.isEmpty ? 0 : ids.length - 1;
    final category = _selectedCategoryIndex.clamp(0, maxCategory);
    final channelId = visible.isEmpty ? null : visible[channel].id;
    if (channel == _selectedChannelIndex &&
        category == _selectedCategoryIndex &&
        channelId == _selectedChannelId) {
      return;
    }
    _selectedChannelIndex = channel;
    _selectedChannelId = channelId;
    _selectedCategoryIndex = category;
    // A reconcile can move either cursor; it only runs after the dataset
    // changed, which repaints the live body anyway.
    _categoryCursor.pulse();
    _notifyChannelCursor();
  }

  /// Put the channel cursor back at the top (a new filter/search starts fresh).
  void resetChannelSelection() {
    final visible = visibleChannels();
    final firstId = visible.isEmpty ? null : visible.first.id;
    if (_selectedChannelIndex == 0 && _selectedChannelId == firstId) return;
    _selectedChannelIndex = 0;
    _selectedChannelId = firstId;
    _notifyChannelCursor();
  }

  /// Park the intra-row cursor back on the row body. No-op when already there.
  void resetChannelColumn() {
    if (_channelColumn == ChannelRowColumn.body) return;
    _channelColumn = ChannelRowColumn.body;
    _notifyChannelCursor();
  }

  /// Move the channel cursor to [index] (clamped), reveal it, and tell the
  /// screen (preview-follow). Vertical motion always lands on the row *body* —
  /// the favorite column never travels with the cursor.
  void selectChannel(int index, {bool reveal = true}) {
    final visible = visibleChannels();
    if (visible.isEmpty) return;
    final next = index.clamp(0, visible.length - 1);
    final changed =
        next != _selectedChannelIndex ||
        visible[next].id != _selectedChannelId ||
        _channelColumn != ChannelRowColumn.body;
    _selectedChannelIndex = next;
    _selectedChannelId = visible[next].id;
    _channelColumn = ChannelRowColumn.body;
    _rememberBrowsed(visible[next].id);
    if (reveal) _revealChannel(next);
    if (changed) _notifyChannelCursor();
    onChannelSelectionChanged(visible[next], channelsFocusNode.hasFocus);
  }

  /// Move the category cursor to [index] (clamped) and reveal it. This only
  /// moves the *highlight* — the filter changes on OK ([onCategoryActivated]).
  void selectCategory(int index, {bool reveal = true}) {
    final ids = orderedCategoryIds();
    if (ids.isEmpty) return;
    final next = index.clamp(0, ids.length - 1);
    if (next != _selectedCategoryIndex) {
      _selectedCategoryIndex = next;
      _notifyCategoryCursor();
    }
    if (reveal) _revealCategory(next);
  }

  /// Park the cursor on [channelId] (e.g. the channel we just came back from
  /// playing), else the first row.
  void restoreSelectionToChannel(String? channelId) {
    final visible = visibleChannels();
    if (visible.isEmpty) return;
    final index = channelId == null
        ? 0
        : visible.indexWhere((channel) => channel.id == channelId);
    selectChannel(index < 0 ? 0 : index);
    focusChannels();
  }

  /// Sync the category cursor to the *active* filter (e.g. after it's changed
  /// from the phone dropdown), without moving focus.
  void syncCategorySelection(String? categoryId) {
    final index = orderedCategoryIds().indexOf(categoryId);
    if (index < 0) return;
    selectCategory(index, reveal: false);
  }

  String _categoryKey(String? id) => id ?? '__all__';

  void _rememberBrowsed(String channelId) {
    _lastBrowsedByCategory[_categoryKey(selectedCategoryId)] = channelId;
  }

  // ── Scroll (exact, because rows are a uniform extent) ──────────────────────

  /// Re-scroll the current selection into view.
  ///
  /// Exists for the case where the *row extent* changes under a selection that
  /// did not move: this list scrolls by `index * extent` arithmetic, so a row
  /// height that arrives late leaves an offset computed against the old one —
  /// the cursor is on the right row, and the list is looking somewhere else.
  /// See `_ChannelListScreenState._resyncLiveRowExtent`.
  ///
  /// [immediate] skips the 140 ms animation, and is what a typed number wants:
  /// a jump of several hundred rows animated in 140 ms is a blur rather than a
  /// transition, and it is the whole reason the jump could land nowhere — any
  /// rebuild during the animation cancels it mid-flight and the list is left
  /// wherever it stopped, which reads as "the channel is off-screen". A `jumpTo`
  /// has no frame in which it can be cancelled.
  void revealSelectedChannel({bool immediate = false}) {
    final visible = visibleChannels();
    if (visible.isEmpty) return;
    _revealChannel(
      _selectedChannelIndex.clamp(0, visible.length - 1),
      immediate: immediate,
    );
  }

  void _revealChannel(int index, {bool immediate = false}) {
    final layout = channelRowLayout?.call();
    if (layout == null) {
      _reveal(
        scrollController,
        index,
        channelRowExtent(),
        immediate: immediate,
      );
      return;
    }
    // Exact top/extent of the row, and an exact end of the list: `jumpTo` is
    // clamped against the real geometry rather than the framework's estimate
    // for the children it has not built yet (which is what a long jump used to
    // land short on).
    final top = layout.offsetAt(index.clamp(0, layout.count - 1));
    _revealSpan(
      scrollController,
      top,
      top + layout.extentAt(index.clamp(0, layout.count - 1)),
      layout.total,
      immediate: immediate,
    );
  }

  void _revealCategory(int index, {bool immediate = false}) => _reveal(
    categoryScrollController,
    index,
    categoryRowExtent(),
    immediate: immediate,
  );

  /// Scroll [controller] the minimum amount to bring row [index] fully into
  /// view. No focus involved, nothing to build first — pure arithmetic.
  void _reveal(
    ScrollController controller,
    int index,
    double extent, {
    bool immediate = false,
  }) {
    if (!controller.hasClients || extent <= 0) return;
    _revealSpan(
      controller,
      index * extent,
      index * extent + extent,
      null,
      immediate: immediate,
    );
  }

  /// The shared tail of every reveal: [top]/[bottom] are the row's exact
  /// bounds, and [totalExtent] — when the caller knows the real total row
  /// height — replaces the framework's `maxScrollExtent`, which is only an
  /// estimate while part of the list is unbuilt.
  void _revealSpan(
    ScrollController controller,
    double top,
    double bottom,
    double? totalExtent, {
    bool immediate = false,
  }) {
    if (!controller.hasClients) return;
    final position = controller.position;
    final viewport = position.viewportDimension;
    double? target;
    if (top < position.pixels) {
      target = top;
    } else if (bottom > position.pixels + viewport) {
      target = bottom - viewport;
    }
    if (target == null) return;
    final estimatedMax = position.maxScrollExtent;
    final maxOffset = totalExtent == null
        ? estimatedMax
        : totalExtent - viewport;
    final clamped = target.clamp(0.0, maxOffset < 0 ? 0.0 : maxOffset);
    if (immediate) {
      controller.jumpTo(clamped);
      return;
    }
    controller.animateTo(
      clamped,
      // `animateTo` short-circuits a zero duration into a `jumpTo`, so this is
      // the reveal's own honouring of "remove animations".
      duration: reduceMotion()
          ? Duration.zero
          : const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
    );
  }

  // ── Region focus moves ─────────────────────────────────────────────────────

  void focusChannels() {
    final visible = visibleChannels();
    if (visible.isEmpty) {
      // Nothing to land on. Every caller has already consumed the key press,
      // so returning silently left the D-pad dead — Down from the search cell
      // went nowhere on a category with no channels. On a wide layout the
      // sidebar is still mounted (the empty message replaces only the list,
      // not the whole tab), so hand it the focus; `focusCategories` is itself
      // a no-op when narrow, where the toolbar dropdown covers this instead.
      focusCategories();
      return;
    }
    // (Re)entering the pane always lands on the row body, never the star.
    resetChannelColumn();
    channelsFocusNode.requestFocus();
    _revealChannel(_selectedChannelIndex.clamp(0, visible.length - 1));
    onChannelSelectionChanged(
      visible[_selectedChannelIndex.clamp(0, visible.length - 1)],
      true,
    );
  }

  /// Enter the channel pane from the sidebar after a category change.
  ///
  /// Landing row, in priority order:
  ///
  /// 1. **[carriedChannelId]** when the new view still draws it — the channel
  ///    the cursor was on before the switch. A filter change is not a jump to
  ///    another list, so a channel that appears in both views (listed in two
  ///    groups, or seen through Favorites) keeps the cursor. Captured by the
  ///    caller *before* `onCategoryActivated`, because the screen may have
  ///    already clamped the cursor to the new list by the time this runs.
  /// 2. **The row this category was left on** ([_lastBrowsedByCategory]) — the
  ///    long-standing per-category memory.
  /// 3. **The top** of the new list.
  void focusChannelsFromCategory({String? carriedChannelId}) {
    final visible = visibleChannels();
    if (visible.isEmpty) return;
    final carried = carriedChannelId == null
        ? -1
        : visible.indexWhere((channel) => channel.id == carriedChannelId);
    final resumeId = _lastBrowsedByCategory[_categoryKey(selectedCategoryId)];
    final resumed = resumeId == null
        ? -1
        : visible.indexWhere((channel) => channel.id == resumeId);
    // Fallback to the top *here* rather than trusting the caller's reset: the
    // screen's `_selectCategory` may have kept the cursor on an index that this
    // list no longer has, and a cursor left past the end would paint no row.
    final index = carried >= 0
        ? carried
        : resumed >= 0
        ? resumed
        : 0;
    // The id travels with the index: `clampSelection` (a refresh, an EPG
    // landing) re-finds the row by id, so leaving it pointing at the previous
    // category's channel would drag the cursor back there on the next reconcile.
    _selectedChannelIndex = index;
    _selectedChannelId = visible[index].id;
    _notifyChannelCursor();
    focusChannels();
  }

  void focusCategories() {
    if (!isWide()) return;
    categoriesFocusNode.requestFocus();
    _revealCategory(_selectedCategoryIndex);
  }

  void focusSearch() => searchCellFocusNode.requestFocus();

  /// The preview panel's controls, when they exist (wide layout).
  bool focusPreviewControls() {
    if (previewFavoriteFocusNode.context == null) return false;
    previewFavoriteFocusNode.requestFocus();
    return true;
  }

  /// Up out of the top of the channel list: the preview controls if they're
  /// there (wide), else straight to the search box (phone). Never wraps.
  void escapeUpFromChannels() {
    if (focusPreviewControls()) return;
    focusSearch();
  }

  // ── Key handling ───────────────────────────────────────────────────────────

  static bool _isActivate(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.gameButtonA ||
      key == LogicalKeyboardKey.space;

  static bool _isPress(KeyEvent event) =>
      event is KeyDownEvent || event is KeyRepeatEvent;

  static bool _isArrow(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight;

  /// The channel list owns the D-pad while it has focus.
  KeyEventResult handleChannelsKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;

    // Digits, and Enter/Select *while a number is being typed* — the confirm
    // key means "take this number", not "play the selected row", for as long as
    // the buffer is up. Only live here, so a search field never loses its
    // digits.
    //
    // Deliberately ahead of the empty-list bail below: a group with no channels
    // draws no rows and answers nothing, and a typed number is the one way back
    // out of it. Bailing first left an empty group unreachable by number.
    if (numberEntry.handleKey(event)) return KeyEventResult.handled;

    final visible = visibleChannels();
    if (visible.isEmpty) {
      // A direction key still drops a half-typed number — nothing moves in an
      // empty group, but the chip must not hang over it until the timeout.
      if (_isArrow(key)) clearDigitBuffer();
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (!_isPress(event)) return KeyEventResult.handled;
      // Navigating away from a half-typed number is a decision to stop entering
      // it; a chip left hanging over a moving cursor reads as a pending jump.
      clearDigitBuffer();
      // The one infinite motion: Down wraps past the last row to the first.
      selectChannel((_selectedChannelIndex + 1) % visible.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (!_isPress(event)) return KeyEventResult.handled;
      clearDigitBuffer();
      if (_selectedChannelIndex == 0) {
        // Never wrap upward — climb out of the list instead. Leaving the pane
        // parks the intra-row cursor back on the body.
        resetChannelColumn();
        escapeUpFromChannels();
      } else {
        selectChannel(_selectedChannelIndex - 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (!_isPress(event)) return KeyEventResult.handled;
      clearDigitBuffer();
      // Left peels the intra-row cursor off the favorite star first; only a
      // second Left crosses into the sidebar.
      if (_channelColumn == ChannelRowColumn.favorite) {
        resetChannelColumn();
        return KeyEventResult.handled;
      }
      if (isWide()) focusCategories();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (!_isPress(event)) return KeyEventResult.handled;
      clearDigitBuffer();
      // Right enters the row's favorite star; always consumed (already on the
      // star, or an empty list) so geometry traversal never runs.
      if (_channelColumn == ChannelRowColumn.body && selectedChannel != null) {
        _channelColumn = ChannelRowColumn.favorite;
        _notifyChannelCursor();
      }
      return KeyEventResult.handled;
    }

    if (_isActivate(key)) return _handleChannelActivate(event);
    return KeyEventResult.ignored;
  }

  /// OK on the selected channel row: the body column plays, the favorite
  /// column toggles. Acts on key-down only — repeats and key-up are swallowed
  /// so a held OK can't re-trigger.
  KeyEventResult _handleChannelActivate(KeyEvent event) {
    final channel = selectedChannel;
    if (channel == null) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      if (_channelColumn == ChannelRowColumn.favorite) {
        onToggleFavorite(channel);
      } else {
        onPlayChannel(channel);
      }
    }
    return KeyEventResult.handled;
  }

  /// The category sidebar owns the D-pad while it has focus.
  KeyEventResult handleCategoriesKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final ids = orderedCategoryIds();
    if (ids.isEmpty) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.arrowDown) {
      if (!_isPress(event)) return KeyEventResult.handled;
      selectCategory((_selectedCategoryIndex + 1) % ids.length); // wraps
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (!_isPress(event)) return KeyEventResult.handled;
      if (_selectedCategoryIndex == 0) {
        // The fix for "stuck in the categories": Up at the top escapes to the
        // search box rather than wrapping back to the bottom.
        focusSearch();
      } else {
        selectCategory(_selectedCategoryIndex - 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (!_isPress(event)) return KeyEventResult.handled;
      focusChannelsFromCategory(carriedChannelId: selectedChannelId);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.handled; // consumed: nothing to the left
    }
    if (_isActivate(key)) {
      if (event is KeyDownEvent) {
        // **Hold = add to the union.** The press is captured here (and consumed,
        // so the row's own activation never fires) and resolved on release:
        // a quick tap switches category as before, a held OK toggles this one
        // into the multi-select set and leaves the D-pad in the sidebar.
        _categoryHoldFired = false;
        _categoryHoldTimer?.cancel();
        _categoryHoldTimer = Timer(categoryHoldDelay, () {
          _categoryHoldTimer = null;
          _categoryHoldFired = true;
          // Only while the sidebar still owns the D-pad: a stray timer after a
          // pane change must not edit the filter behind the user's back.
          if (!categoriesFocusNode.hasFocus) return;
          onCategoryToggled?.call(selectedCategoryId);
        });
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent) {
        _categoryHoldTimer?.cancel();
        _categoryHoldTimer = null;
        if (_categoryHoldFired) {
          _categoryHoldFired = false;
          return KeyEventResult.handled;
        }
        // Captured before the filter changes: this is the "keep the channel if
        // the new category also lists it" candidate.
        final carriedChannelId = selectedChannelId;
        onCategoryActivated(selectedCategoryId);
        // Category activation updates the screen's filter synchronously, so
        // visibleChannels() now represents the selected category. Enter that
        // result immediately instead of leaving the user in the sidebar and
        // requiring a separate Right press. Empty categories deliberately keep
        // focus here so the D-pad is not moved onto a list with no target.
        focusChannelsFromCategory(carriedChannelId: carriedChannelId);
        return KeyEventResult.handled;
      }
      // Repeats of a held key: swallowed, so they neither re-arm the timer nor
      // activate anything.
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The preview panel's Favorite / Catch-up controls sit between the search box
  /// and the channel list.
  KeyEventResult handlePreviewControlKey(bool fromCatchup, KeyEvent event) {
    final key = event.logicalKey;
    if (!_isArrow(key)) return KeyEventResult.ignored;
    if (!_isPress(event)) return KeyEventResult.handled;

    if (key == LogicalKeyboardKey.arrowDown) {
      focusChannels();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      focusSearch();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (!fromCatchup && previewCatchupFocusNode.context != null) {
        previewCatchupFocusNode.requestFocus();
      } else {
        focusCategories();
      }
      return KeyEventResult.handled;
    }
    // arrowRight
    if (fromCatchup && previewFavoriteFocusNode.context != null) {
      previewFavoriteFocusNode.requestFocus();
    }
    return KeyEventResult.handled;
  }

  /// Search box: Down drops into the channel list, Up climbs to the content tabs.
  KeyEventResult handleSearchCellKey(FocusNode node, KeyEvent event) {
    if (!searchCellFocusNode.hasFocus) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      if (!_isPress(event)) return KeyEventResult.handled;
      focusChannels();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (!_isPress(event)) return KeyEventResult.handled;
      onFocusTabs();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ── Digit-entry channel jump ───────────────────────────────────────────────

  /// The typed-number buffer, shared verbatim with the fullscreen player
  /// ([ChannelNumberEntry]) so the list and the player cannot disagree about
  /// what a digit does, what matches, or when it commits.
  late final ChannelNumberEntry numberEntry = ChannelNumberEntry(
    channels: allChannels,
    onCommitted: onNumberCommitted,
  );

  String get digitBuffer => numberEntry.digits;

  /// The channel the typed digits currently resolve to, or null. Drawn as the
  /// chip's second line so a partial number shows its destination before it
  /// commits.
  Channel? get digitMatch => numberEntry.match;

  /// The chip's second line — the match's name, or `No Data Found`.
  String get digitMatchLabel => numberEntry.matchLabel;

  void appendDigit(int digit) => numberEntry.appendDigit(digit);

  void commitDigitBuffer() => numberEntry.commit();

  void clearDigitBuffer() => numberEntry.clear();

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _categoryHoldTimer?.cancel();
    _categoryHoldTimer = null;
    numberEntry.dispose();
    _channelCursor.dispose();
    _categoryCursor.dispose();
    channelsFocusNode.dispose();
    categoriesFocusNode.dispose();
    searchCellFocusNode.dispose();
    previewFavoriteFocusNode.dispose();
    previewCatchupFocusNode.dispose();
    super.dispose();
  }
}

/// One slice of [LiveFocusCoordinator]'s state, published as its own
/// [Listenable] so a consumer rebuilds only for the state it draws.
/// [pulse] is inert after [dispose] — the coordinator's teardown order is not
/// something callers should have to reason about.
class _CoordinatorSlice extends ChangeNotifier {
  bool _disposed = false;

  void pulse() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
