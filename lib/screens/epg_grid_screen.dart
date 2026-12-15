import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/library_repository.dart';
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import '../widgets/artwork_cache.dart';
import '../widgets/image_utils.dart';

/// EPG timeline grid: one row per channel, programme cells positioned on a
/// shared time axis (now − 1h → now + 24h, fixed scale).
///
/// Navigation uses an explicit **selection cursor**, not Flutter's geometry
/// traversal. The screen owns `_selectedRow` + a `_cursorTime`; the selected
/// programme on a row is the one airing at the cursor time. A single [Focus]
/// on the grid captures the D-pad and moves the selection deterministically —
/// Left/Right step programme boundaries, Up/Down change channel **keeping the
/// time column** (the way a TV guide should feel), and the screen drives the
/// pan/scroll itself. This means navigation never depends on whether a lazy
/// row or an async programme cell happens to be built, and the cells
/// themselves are cheap (no per-cell focus node / InkWell / Material), so
/// scrolling stays smooth on long, dense guides.
///
/// OK on a *current* programme plays the channel; on a *past* programme of an
/// archive-capable channel it plays catch-up; anything else plays the channel
/// live too. **A long press** (a hold on OK, or a touch long-press) opens the
/// details dialog instead — the same dialog a plain tap used to open. A channel
/// with **no guide data** is still a channel: its row is selectable, tapping its
/// name or pressing OK watches it (its strip says so).
class EpgGridScreen extends StatefulWidget {
  final LibraryRepository repo;

  /// Channels to list (the caller's filtered/visible set), in display order.
  final List<Channel> channels;

  /// Plays [Channel] live (the caller owns resolution + the player route).
  final void Function(Channel channel) onPlayChannel;

  /// Plays a past [Programme] via catch-up (caller resolves the archive).
  final void Function(Channel channel, Programme programme) onPlayArchive;

  /// The channel the caller came from (the one being watched): the grid opens
  /// with its row selected and its *current* programme under the cursor, so a
  /// guide opened from the player starts where the viewer already is. Null
  /// opens on the first row, which is what the plain "TV guide" button does.
  final String? initialChannelId;

  const EpgGridScreen({
    super.key,
    required this.repo,
    required this.channels,
    required this.onPlayChannel,
    required this.onPlayArchive,
    this.initialChannelId,
  });

  @override
  State<EpgGridScreen> createState() => _EpgGridScreenState();
}

class _EpgGridScreenState extends State<EpgGridScreen>
    with SingleTickerProviderStateMixin {
  static const _pxPerMinute = 4.0; // 30-min slot = 120px
  static const _rowHeight = 52.0;
  static const _channelColumnWidth = 168.0;

  late final DateTime _windowStart = _floorToHalfHour(
    DateTime.now().subtract(const Duration(hours: 1)),
  );
  late final DateTime _windowEnd = _windowStart.add(const Duration(hours: 25));

  double get _totalWidth =>
      _windowEnd.difference(_windowStart).inMinutes * _pxPerMinute;

  /// The hour ruler is ~50 `Positioned`/`Align`/`Text` ticks whose geometry
  /// depends only on the `late final` window bounds — yet it used to be rebuilt
  /// from scratch on every `setState`, i.e. on every D-pad press. Built once and
  /// handed back by identity, so the element tree skips the whole subtree; the
  /// shared `_hOffset` translate lives in a `ValueListenableBuilder` *inside* it,
  /// so panning still repaints without rebuilding a single tick.
  late final Widget _hourHeaderWidget = _buildHourHeader();

  /// Shared horizontal offset for the header + every row.
  final ValueNotifier<double> _hOffset = ValueNotifier(0);
  final ScrollController _vController = ScrollController();

  /// Smooth horizontal pans (D-pad reveal / jump-to-now); touch drag sets the
  /// offset directly instead.
  late final AnimationController _panController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<double>? _panTween;

  /// The grid's single D-pad focus target — cells are not individually
  /// focusable, so navigation is a pure selection model.
  final FocusNode _gridFocus = FocusNode(debugLabel: 'epg.grid');

  /// Selection cursor: which channel row, and the anchor time whose programme
  /// is selected. Up/Down keep [_cursorTime] so movement holds the time column.
  int _selectedRow = 0;
  late DateTime _cursorTime = DateTime.now();

  /// The selected programme's index within the current row's list — the single
  /// source of truth for the highlight and the detail bar. Left/Right step this
  /// directly (pure index stepping, immune to overlapping/gappy guide data);
  /// only a row change re-derives it from [_cursorTime] via [_selectedIndexIn].
  int _selectedCol = 0;

  /// Width of the timeline area (viewport minus the channel column), cached
  /// from the body [LayoutBuilder] for the reveal/clamp math.
  double _timelineWidth = 0;

  /// Resolved per-channel programmes, loaded lazily and request-coalesced: rows
  /// built in the same frame share one `programmesForChannels` query.
  final Map<String, List<Programme>> _programmes = {};
  final Set<String> _requested = {};
  final Set<String> _pendingBatch = {};
  bool _batchScheduled = false;

  /// Watches for the cached guide being replaced under this screen.
  StreamSubscription<String>? _guideLanded;

  static DateTime _floorToHalfHour(DateTime t) =>
      DateTime(t.year, t.month, t.day, t.hour, t.minute < 30 ? 0 : 30);

  /// HH:mm — the one formatter for the ruler, detail bar and details dialog.
  static String _hm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    _panController.addListener(() {
      final tween = _panTween;
      if (tween != null) _hOffset.value = tween.value;
    });
    // A row's programmes are read once and kept, which was safe while the guide
    // was always settled before any list existed. `LibraryRepository.load` now
    // refreshes it behind the channel list, so the grid can be opened *during*
    // a refresh — and would then hold whatever it read (a stale guide, or an
    // empty one on a first load) with no way to catch up short of backing out
    // and re-entering.
    _guideLanded = widget.repo.db.epgChanged.listen((sourceId) {
      if (sourceId == widget.repo.source.id) _reloadLoadedRows();
    });
    if (widget.channels.isNotEmpty) {
      // Coming from the player: start on the channel being watched, not on the
      // top of the list.
      final initial = widget.initialChannelId == null
          ? -1
          : widget.channels.indexWhere(
              (channel) => channel.id == widget.initialChannelId,
            );
      if (initial > 0) {
        _selectedRow = initial.clamp(0, widget.channels.length - 1);
      }
      _ensureLoaded(widget.channels[_selectedRow].id);
    }
    // Open at "now" minus a little context.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpToNow();
      // Coming from the player the channel may be anywhere in the list: slide
      // to it (see [_revealRow]) instead of teleporting there.
      _revealRow(
        _selectedRow,
        settleFromAbove: widget.initialChannelId != null && _selectedRow > 0,
      );
    });
  }

  @override
  void dispose() {
    unawaited(_guideLanded?.cancel());
    _panController.dispose();
    _hOffset.dispose();
    _vController.dispose();
    _gridFocus.dispose();
    super.dispose();
  }

  // ── Programme loading ──────────────────────────────────────────────────────

  void _ensureLoaded(String channelId) {
    if (_programmes.containsKey(channelId) || _requested.contains(channelId)) {
      return;
    }
    _requested.add(channelId);
    _pendingBatch.add(channelId);
    if (!_batchScheduled) {
      _batchScheduled = true;
      scheduleMicrotask(_runBatch);
    }
  }

  /// Re-reads every row already on screen after the guide was replaced.
  ///
  /// Deliberately re-queries rather than clearing [_programmes] first: the rows
  /// are replaced in place when the query returns, so a refresh does not blink
  /// the whole grid through an empty state on its way to the new guide. Rows
  /// never loaded are left alone — [_ensureLoaded] reads them when they scroll
  /// into view, by which time they read the new guide anyway.
  void _reloadLoadedRows() {
    if (_programmes.isEmpty) return;
    _pendingBatch.addAll(_programmes.keys);
    if (!_batchScheduled) {
      _batchScheduled = true;
      scheduleMicrotask(_runBatch);
    }
  }

  Future<void> _runBatch() async {
    _batchScheduled = false;
    final ids = _pendingBatch.toList();
    _pendingBatch.clear();
    if (ids.isEmpty) return;
    List<Programme> forId(Map<String, List<Programme>> byChannel, String id) =>
        byChannel[id] ?? const [];
    try {
      final byChannel = await widget.repo.db.programmesForChannels(
        widget.repo.source.id,
        ids,
        from: _windowStart,
        to: _windowEnd,
      );
      if (!mounted) return;
      setState(() {
        for (final id in ids) {
          _programmes[id] = forId(byChannel, id);
        }
        _resolveSelectedColOnLoad(ids);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        for (final id in ids) {
          _programmes[id] = const [];
        }
      });
    }
  }

  /// Once the *selected* row's programmes finish loading, resolve which one the
  /// held cursor time selects — so the initial selection (and the detail bar)
  /// appears as soon as row 0 loads, and a row we scrolled onto before its data
  /// arrived catches up.
  void _resolveSelectedColOnLoad(List<String> loadedIds) {
    if (widget.channels.isEmpty) return;
    final selectedId = widget.channels[_selectedRow].id;
    if (!loadedIds.contains(selectedId)) return;
    final col = _resolveColForRow(_selectedRow);
    if (col >= 0) _selectedCol = col;
  }

  // ── Geometry / reveal ──────────────────────────────────────────────────────

  double _offsetForTime(DateTime time) =>
      time.difference(_windowStart).inMinutes * _pxPerMinute;

  double get _maxOffset =>
      (_totalWidth - _timelineWidth).clamp(0.0, double.infinity);

  /// Set the offset directly (touch drag), cancelling any running pan.
  void _panTo(double offset) {
    _panController.stop();
    _hOffset.value = offset.clamp(0.0, _maxOffset);
  }

  /// Smoothly pan to [target] (D-pad reveal / jump-to-now).
  void _animatePanTo(double target) {
    final clamped = target.clamp(0.0, _maxOffset);
    if ((clamped - _hOffset.value).abs() < 0.5) return;
    _panTween = Tween<double>(begin: _hOffset.value, end: clamped).animate(
      CurvedAnimation(parent: _panController, curve: Curves.easeOutCubic),
    );
    _panController.forward(from: 0);
  }

  /// Keep the programme at [index] of the row's [items] horizontally in view.
  ///
  /// The reveal must use the row's **painted** geometry, not the programme's
  /// own times. [_cellWidth] truncates an entry that overruns the next one's
  /// start (bad guide runtimes), and revealing without that `nextStart` let an
  /// overlong entry claim a span it never drew: one entry whose stop landed a
  /// day out asked to reveal thousands of pixels of cell, which panned the
  /// timeline to its far-right clamp and left the ~24 px cell that was actually
  /// painted — and the selection highlight with it — completely off-screen.
  /// That is the "browse right along one channel and the guide jumps somewhere
  /// with no apparent focus" report, and it needs exactly one bad entry on one
  /// channel to happen.
  void _revealProgrammeAt(List<Programme> items, int index) {
    if (index < 0 || index >= items.length) return;
    final programme = items[index];
    final left = _offsetForTime(_clampStart(programme));
    final width = _cellWidth(
      programme,
      _windowStart,
      _windowEnd,
      nextStart: index + 1 < items.length ? items[index + 1].start : null,
    );
    final offset = _hOffset.value;
    // A cell wider than the viewport can't be framed by its end: the title is
    // drawn at the left edge, so ending-aligned reveal would scroll it away and
    // leave a blank stretch of fill as the only sign of the cursor. Anchor the
    // start instead — the same answer as "it's off the left edge".
    if (left < offset || width >= _timelineWidth) {
      _animatePanTo(left - 24);
    } else if (left + width > offset + _timelineWidth) {
      _animatePanTo(left + width - _timelineWidth + 24);
    }
  }

  /// Scroll the vertical list so channel [row] sits centered in the viewport —
  /// a row that hugged the bottom edge would be covered by the detail bar.
  ///
  /// [settleFromAbove] is the **"opened from playback"** variant: the list lands
  /// one viewport above the target and then eases the rest, so entering the
  /// guide from a channel visibly *scrolls to* that channel. Animating the whole
  /// distance from the top is a sub-second blur on a playlist of hundreds of
  /// rows, and teleporting (or doing nothing) read as "the guide ignored the
  /// channel I was watching".
  void _revealRow(int row, {bool settleFromAbove = false}) {
    if (!_vController.hasClients) return;
    final position = _vController.position;
    final target =
        (row * _rowHeight - (position.viewportDimension - _rowHeight) / 2)
            .clamp(0.0, position.maxScrollExtent);
    if (settleFromAbove) {
      final lead = (target - position.viewportDimension).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if ((lead - position.pixels).abs() > 0.5) _vController.jumpTo(lead);
    }
    if ((target - position.pixels).abs() < 0.5) return;
    _vController.animateTo(
      target,
      duration: Duration(milliseconds: settleFromAbove ? 420 : 220),
      curve: Curves.easeOutCubic,
    );
  }

  DateTime _clampStart(Programme p) =>
      p.start.isBefore(_windowStart) ? _windowStart : p.start;

  void _jumpToNow() {
    if (!mounted) return;
    final now = DateTime.now();
    setState(() {
      _cursorTime = now;
      final col = _resolveColForRow(_selectedRow);
      if (col >= 0) _selectedCol = col;
    });
    // Instant, not animated: the guide should open already at "now", and an
    // auto-started ticker here would fight the widget-test clock.
    _panTo(_offsetForTime(now) - 120);
  }

  // ── Selection / navigation ─────────────────────────────────────────────────

  /// The currently selected (channel, programme), or null when the selected
  /// row has no loaded programmes yet.
  (Channel, Programme)? get _selection {
    if (widget.channels.isEmpty) return null;
    final channel = widget.channels[_selectedRow];
    final items = _programmes[channel.id];
    if (items == null || items.isEmpty) return null;
    final index = _selectedCol.clamp(0, items.length - 1);
    return (channel, items[index]);
  }

  /// Re-derive [_selectedCol] for [row] from the held [_cursorTime]. Returns the
  /// programme index, or -1 when that row has no loaded programmes yet.
  int _resolveColForRow(int row) {
    if (row < 0 || row >= widget.channels.length) return -1;
    final items = _programmes[widget.channels[row].id];
    if (items == null || items.isEmpty) return -1;
    return _selectedIndexIn(items, _cursorTime);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;

    // **OK is resolved on release**, so a hold can mean the details dialog.
    // Acting on the first down would make the long press impossible on a
    // remote — and a repeat would fire a play per key echo.
    if (_isActivateKey(key)) {
      if (event is KeyUpEvent) {
        if (!_okHolding) return KeyEventResult.ignored;
        final long = _okLongFired;
        _okHolding = false;
        _okLongFired = false;
        if (long) {
          _showSelectedDetails();
        } else {
          _activateSelected();
        }
        return KeyEventResult.handled;
      }
      if (event is KeyDownEvent) {
        if (!_okHolding) {
          _okHolding = true;
          _okLongFired = false;
        }
        return KeyEventResult.handled;
      }
      // A repeat while held: that is the long press. Swallow it; the action
      // waits for the release (opening the dialog under a held key would leave
      // the remaining repeats to activate a button in it).
      if (_okHolding && !_okLongFired) {
        _okLongFired = true;
        // Give the hold a visible acknowledgement: the selected cell is already
        // highlighted, and the dialog opens on release.
        return KeyEventResult.handled;
      }
      return KeyEventResult.handled;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      // At the top row, let focus escape upward to the AppBar action instead of
      // being trapped in the grid.
      if (_selectedRow == 0) return KeyEventResult.ignored;
      return _moveRow(-1);
    }
    if (key == LogicalKeyboardKey.arrowDown) return _moveRow(1);
    if (key == LogicalKeyboardKey.arrowLeft) return _moveColumn(-1);
    if (key == LogicalKeyboardKey.arrowRight) return _moveColumn(1);
    return KeyEventResult.ignored;
  }

  static bool _isActivateKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.space;

  /// Move the selection [delta] rows, clamped (no wrap). Keeps [_cursorTime] so
  /// the time column holds; re-derives the selected programme on the new row
  /// (the one airing at the held time) and drives the vertical scroll.
  KeyEventResult _moveRow(int delta) {
    final channels = widget.channels;
    if (channels.isEmpty) return KeyEventResult.handled;
    final next = (_selectedRow + delta).clamp(0, channels.length - 1);
    if (next == _selectedRow) return KeyEventResult.handled;
    _ensureLoaded(channels[next].id);
    setState(() {
      _selectedRow = next;
      // Hold the time column: pick the programme airing at [_cursorTime] on the
      // new row. When the row isn't loaded yet, _runBatch derives it on arrival.
      final col = _resolveColForRow(next);
      if (col >= 0) _selectedCol = col;
    });
    _revealRow(next);
    // The selected programme sits at the same time, so it's usually already in
    // view; reveal it anyway in case its span extends off-screen.
    final items = _programmes[channels[next].id];
    if (items != null && items.isNotEmpty) {
      _revealProgrammeAt(items, _selectedCol.clamp(0, items.length - 1));
    }
    return KeyEventResult.handled;
  }

  /// Step the selection [delta] programmes along the current row, clamped (no
  /// wrap). Pure index stepping — the highlight follows [_selectedCol], not a
  /// re-resolution of [_cursorTime], so overlapping/duplicate guide entries
  /// can't trap the cursor. [_cursorTime] tracks the new programme's start so a
  /// later Up/Down still holds the right time column.
  KeyEventResult _moveColumn(int delta) {
    final channels = widget.channels;
    if (channels.isEmpty) return KeyEventResult.handled;
    final items = _programmes[channels[_selectedRow].id];
    if (items == null || items.isEmpty) return KeyEventResult.handled;
    final current = _selectedCol.clamp(0, items.length - 1);
    final next = (current + delta).clamp(0, items.length - 1);
    if (next == current) {
      if (_selectedCol != current) setState(() => _selectedCol = current);
      return KeyEventResult.handled;
    }
    final programme = items[next];
    setState(() {
      _selectedCol = next;
      _cursorTime = _clampStart(programme);
    });
    _revealProgrammeAt(items, next);
    return KeyEventResult.handled;
  }

  /// A hold on OK is a long press; the action fires on release.
  bool _okHolding = false;
  bool _okLongFired = false;

  void _activateSelected() {
    final selection = _selection;
    if (selection == null) {
      // A row whose guide never loaded (or a provider with no EPG at all) is
      // still a channel: OK watches it. The old code returned here, which is
      // why such a channel could not be watched from the guide at all.
      _playRow(_selectedRow);
      return;
    }
    _playProgramme(selection.$1, selection.$2);
  }

  /// Watch: a past programme on an archive channel is catch-up, everything else
  /// is the channel live (a future programme has nothing to watch yet, and a
  /// past one on a channel without an archive is gone — the channel is the
  /// closest thing to what the cell promised).
  void _playProgramme(Channel channel, Programme programme) {
    final isPast = !programme.stop.isAfter(DateTime.now());
    if (isPast && channel.hasArchive) {
      widget.onPlayArchive(channel, programme);
      return;
    }
    widget.onPlayChannel(channel);
  }

  void _playRow(int row) {
    if (row < 0 || row >= widget.channels.length) return;
    widget.onPlayChannel(widget.channels[row]);
  }

  /// The long press: the details dialog for the selected programme, if any.
  void _showSelectedDetails() {
    final selection = _selection;
    if (selection == null) return;
    _showProgrammeDetails(selection.$1, selection.$2);
  }

  /// Touch: select the tapped cell and **watch it** (short tap); the long press
  /// is the details dialog.
  void _selectAndActivate(int row, Programme programme) {
    _selectCell(row, programme);
    _playProgramme(widget.channels[row], programme);
  }

  void _selectAndShowDetails(int row, Programme programme) {
    _selectCell(row, programme);
    _showProgrammeDetails(widget.channels[row], programme);
  }

  void _selectCell(int row, Programme programme) {
    final items = _programmes[widget.channels[row].id] ?? const [];
    final index = items.indexOf(programme);
    setState(() {
      _selectedRow = row;
      if (index >= 0) _selectedCol = index;
      _cursorTime = _clampStart(programme);
    });
    _gridFocus.requestFocus();
  }

  /// Touch: the channel column. Select the row and watch the channel — the only
  /// way to start a channel that has no guide cells to tap.
  void _playRowFromTap(int row) {
    setState(() => _selectedRow = row);
    _gridFocus.requestFocus();
    _playRow(row);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.epgTitle),
        actions: [
          IconButton(
            tooltip: l10n.epgJumpToNow,
            icon: const Icon(Icons.today_rounded),
            onPressed: _jumpToNow,
          ),
        ],
      ),
      // Edge-to-edge (targetSdk 35+). Wrapping *outside* the LayoutBuilder is
      // deliberate: the timeline width and the row cursor's index→offset maths
      // are both derived from these constraints, so insetting here keeps the
      // grid's own geometry self-consistent rather than letting it compute
      // against a viewport that the system bar partly covers.
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            _timelineWidth = (constraints.maxWidth - _channelColumnWidth).clamp(
              0.0,
              double.infinity,
            );
            return Focus(
              focusNode: _gridFocus,
              autofocus: true,
              onKeyEvent: _onKey,
              // A hold that loses focus (a dialog opened over the grid, the
              // route covered) must not leave OK armed for the next press.
              onFocusChange: (hasFocus) {
                if (!hasFocus) {
                  _okHolding = false;
                  _okLongFired = false;
                }
              },
              child: GestureDetector(
                onHorizontalDragUpdate: (details) =>
                    _panTo(_hOffset.value - details.delta.dx),
                child: Column(
                  children: [
                    _hourHeaderWidget,
                    const Divider(height: 1, color: AppColors.line),
                    Expanded(
                      child: widget.channels.isEmpty
                          ? Center(
                              child: Text(
                                l10n.epgNoChannels,
                                style: const TextStyle(
                                  color: AppColors.textLo,
                                ),
                              ),
                            )
                          : ListView.builder(
                              controller: _vController,
                              itemExtent: _rowHeight,
                              itemCount: widget.channels.length,
                              itemBuilder: (context, i) {
                                final channel = widget.channels[i];
                                _ensureLoaded(channel.id);
                                return _ChannelRow(
                                  channel: channel,
                                  programmes:
                                      _programmes[channel.id] ?? const [],
                                  isSelectedRow: i == _selectedRow,
                                  selectedIndex: i == _selectedRow
                                      ? _selectedCol
                                      : -1,
                                  windowStart: _windowStart,
                                  windowEnd: _windowEnd,
                                  pxPerMinute: _pxPerMinute,
                                  timelineWidth: _timelineWidth,
                                  channelColumnWidth: _channelColumnWidth,
                                  hOffset: _hOffset,
                                  onTapProgramme: (programme) =>
                                      _selectAndActivate(i, programme),
                                  onLongPressProgramme: (programme) =>
                                      _selectAndShowDetails(i, programme),
                                  onTapChannel: () => _playRowFromTap(i),
                                );
                              },
                            ),
                    ),
                    _focusedDetailBar(),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Detail strip for the selected cell: cells too narrow for their title (a
  /// 15-minute programme is ~60px wide) get their full name/time read here.
  ///
  /// A row with **no guide data** shows its channel here instead of an empty
  /// strip: such a channel used to be unselectable in any meaningful way, and a
  /// blank bar read as "nothing is selected" rather than "there is nothing to
  /// say about this channel".
  Widget _focusedDetailBar() {
    final l10n = AppLocalizations.of(context);
    final selection = _selection;
    if (selection == null) {
      if (widget.channels.isEmpty) return const SizedBox.shrink();
      final channel = widget.channels[_selectedRow];
      final display =
          '${channel.number != null ? '${channel.number} ' : ''}${channel.name}';
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        decoration: const BoxDecoration(
          color: AppColors.panel,
          border: Border(top: BorderSide(color: AppColors.line)),
        ),
        child: Text(
          l10n.epgNoGuideData(display),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: AppColors.textLo, fontSize: 12),
        ),
      );
    }
    final (channel, programme) = selection;
    final description = programme.description;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      decoration: const BoxDecoration(
        color: AppColors.panel,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            programme.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.textHi,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '${channel.name} · ${_hm(programme.start)} – ${_hm(programme.stop)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.textLo, fontSize: 12),
          ),
          if (description != null && description.isNotEmpty) ...[
            const SizedBox(height: 4),
            // Give the synopsis its own room (up to three lines) instead of
            // cramming it onto the meta line — the reported "make the box bigger
            // to fit all the text".
            Text(
              description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textLo,
                fontSize: 12,
                height: 1.3,
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _showProgrammeDetails(Channel channel, Programme programme) {
    final l10n = AppLocalizations.of(context);
    final now = DateTime.now();
    final isCurrent =
        !programme.start.isAfter(now) && programme.stop.isAfter(now);
    final isPast = !programme.stop.isAfter(now);
    final canCatchup = isPast && channel.hasArchive;

    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.panel,
        title: Text(
          programme.title,
          style: const TextStyle(color: AppColors.textHi),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${channel.name} · ${_hm(programme.start)} – ${_hm(programme.stop)}',
              style: const TextStyle(color: AppColors.textLo, fontSize: 13),
            ),
            if (programme.description case final description?) ...[
              const SizedBox(height: 10),
              Text(
                description,
                maxLines: 10,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.textLo),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            // Keep a focused control on a TV remote even when no contextual
            // action button renders (a future programme, or a past one on a
            // non-archive channel) — otherwise the dialog opens with nothing
            // focused and the D-pad has no target.
            autofocus: !canCatchup && !isCurrent,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.commonClose),
          ),
          if (canCatchup)
            FilledButton.icon(
              autofocus: true,
              icon: const Icon(Icons.replay_rounded, size: 18),
              label: Text(l10n.epgWatchCatchup),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onPlayArchive(channel, programme);
              },
            )
          else if (isCurrent)
            FilledButton.icon(
              autofocus: true,
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text(l10n.epgPlayLive),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onPlayChannel(channel);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildHourHeader() {
    final hours = <Widget>[];
    var tick = _windowStart;
    while (tick.isBefore(_windowEnd)) {
      hours.add(
        Positioned(
          left: _offsetForTime(tick),
          top: 0,
          bottom: 0,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              _hm(tick),
              style: const TextStyle(color: AppColors.textLo, fontSize: 12),
            ),
          ),
        ),
      );
      tick = tick.add(const Duration(minutes: 30));
    }
    return SizedBox(
      height: 28,
      child: Row(
        children: [
          const SizedBox(width: _channelColumnWidth),
          Expanded(
            child: ClipRect(
              child: ValueListenableBuilder<double>(
                valueListenable: _hOffset,
                builder: (context, offset, child) => Transform.translate(
                  offset: Offset(-offset, 0),
                  child: child,
                ),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 0,
                  maxWidth: _totalWidth,
                  child: SizedBox(
                    width: _totalWidth,
                    child: Stack(children: hours),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Index of the programme selected at [t]: the one whose [start, stop) contains
/// [t] — the **latest-starting** such programme when guide entries overlap, so
/// it matches the front-painted cell — else (in a gap, or before the first) the
/// last one starting at/before [t], else the first. [items] must be sorted by
/// start. -1 when empty.
int _selectedIndexIn(List<Programme> items, DateTime t) {
  if (items.isEmpty) return -1;
  int? containing;
  for (var i = 0; i < items.length; i++) {
    final p = items[i];
    if (!p.start.isAfter(t) && p.stop.isAfter(t)) containing = i;
  }
  if (containing != null) return containing;
  var index = 0;
  for (var i = 0; i < items.length; i++) {
    if (!items[i].start.isAfter(t)) {
      index = i;
    } else {
      break;
    }
  }
  return index;
}

/// Painted width of [programme]'s cell. [nextStart] — the following
/// programme's start — visually truncates an overlong entry (bad guide
/// runtimes, e.g. a 13:00–17:00 row overlapping the 14:00 one) so cells never
/// overlap; the detail bar still shows the programme's real times.
double _cellWidth(
  Programme programme,
  DateTime windowStart,
  DateTime windowEnd, {
  DateTime? nextStart,
}) {
  final start = programme.start.isBefore(windowStart)
      ? windowStart
      : programme.start;
  var stop = programme.stop.isAfter(windowEnd) ? windowEnd : programme.stop;
  if (nextStart != null &&
      nextStart.isAfter(start) &&
      nextStart.isBefore(stop)) {
    stop = nextStart;
  }
  final width =
      stop.difference(start).inMinutes * _EpgGridScreenState._pxPerMinute;
  return width < 24 ? 24 : width;
}

/// One programme's paint geometry plus its (constant) semantics label.
///
/// All four values depend only on the row's programme list, the fixed time
/// window and the channel name — none of them change while the row is panned.
/// They used to be recomputed inside the row's `ValueListenableBuilder`, which
/// re-runs at 60 fps for the whole duration of a pan: two `DateTime.difference`
/// calls and a four-part interpolated string per *cell* per *frame*. Computing
/// them once per row build moves that work off the pan path entirely.
class _CellLayout {
  final Programme programme;
  final double left;
  final double width;
  final String semanticsLabel;

  const _CellLayout({
    required this.programme,
    required this.left,
    required this.width,
    required this.semanticsLabel,
  });
}

class _ChannelRow extends StatelessWidget {
  /// Subtle full-row lift behind the selected channel (sits over the scaffold
  /// ink; the cells keep their own fills on top).
  static final Color _rowTint = AppColors.panelHi.withValues(alpha: 0.45);

  /// The row's own fill: every channel owns a **full-width band**, whether or
  /// not its guide data covers the visible window. The page background showing
  /// between cells read as a hole in the grid ("пустое поле") rather than as
  /// part of the channel's row.
  static final Color _rowFill = AppColors.panel;
  static final Color _selectedRowFill = Color.alphaBlend(_rowTint, _rowFill);

  final Channel channel;
  final List<Programme> programmes;
  final bool isSelectedRow;

  /// The selected programme index on this row, or -1 when it isn't the selected
  /// row. Driven by the grid's [_EpgGridScreenState._selectedCol] so the
  /// highlight matches index stepping exactly (no per-row re-resolution).
  final int selectedIndex;
  final DateTime windowStart;
  final DateTime windowEnd;
  final double pxPerMinute;
  final double timelineWidth;
  final double channelColumnWidth;
  final ValueNotifier<double> hOffset;
  final ValueChanged<Programme> onTapProgramme;
  final ValueChanged<Programme> onLongPressProgramme;
  final VoidCallback onTapChannel;

  const _ChannelRow({
    required this.channel,
    required this.programmes,
    required this.isSelectedRow,
    required this.selectedIndex,
    required this.windowStart,
    required this.windowEnd,
    required this.pxPerMinute,
    required this.timelineWidth,
    required this.channelColumnWidth,
    required this.hOffset,
    required this.onTapProgramme,
    required this.onLongPressProgramme,
    required this.onTapChannel,
  });

  double _left(DateTime time) =>
      time.difference(windowStart).inMinutes * pxPerMinute;

  DateTime _clampStart(Programme p) =>
      p.start.isBefore(windowStart) ? windowStart : p.start;

  /// Pan-invariant geometry + labels for every programme on the row, computed
  /// once per row build (a discrete setState — a key press, a load) rather than
  /// per pan frame. Index-parallel to [programmes] by construction.
  List<_CellLayout> _layouts(AppLocalizations l10n) {
    final total = programmes.length;
    return [
      for (var i = 0; i < total; i++)
        _CellLayout(
          programme: programmes[i],
          left: _left(_clampStart(programmes[i])),
          width: _cellWidth(
            programmes[i],
            windowStart,
            windowEnd,
            nextStart: i + 1 < total ? programmes[i + 1].start : null,
          ),
          semanticsLabel: l10n.epgCellSemantics(
            programmes[i].title,
            channel.name,
            _EpgGridScreenState._hm(programmes[i].start),
            _EpgGridScreenState._hm(programmes[i].stop),
            i + 1,
            total,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final layouts = _layouts(AppLocalizations.of(context));
    // A full-row lift plus an accent bar in the channel column marks the active
    // channel across the whole width — so it's clear *which* row the cursor is on
    // even when the selected cell sits far along the timeline. A ColoredBox (no
    // border/inset) keeps every row's timeline aligned with the hour ruler.
    return ColoredBox(
      color: isSelectedRow ? _selectedRowFill : _rowFill,
      child: Row(
        children: [
          SizedBox(
            width: channelColumnWidth,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // The channel column is the only target a guide-less channel has:
              // tapping its name watches the channel.
              onTap: onTapChannel,
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        if (channel.logo case final logo? when logo.isNotEmpty)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: CachedNetworkImage(
                              imageUrl: logo,
                              // Shared cache + direct-then-proxy fetcher: see
                              // [artworkCacheManager].
                              cacheManager: artworkCacheManager,
                              width: 30,
                              height: 30,
                              // Contain, like every other channel-logo surface:
                              // a square `cover` crops a wide wordmark's ends and
                              // a tall logo's top, which is not what a logo is.
                              fit: BoxFit.contain,
                              memCacheWidth: imageCacheSize(context, 30),
                              errorWidget: (_, url, error) {
                                logImageFailure(error, url);
                                return const SizedBox(width: 30);
                              },
                            ),
                          )
                        else
                          const SizedBox(width: 30),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            channel.number != null
                                ? '${channel.number} ${channel.name}'
                                : channel.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textHi,
                              fontSize: 12,
                              fontWeight: isSelectedRow
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isSelectedRow)
                    Positioned(
                      left: 0,
                      top: 8,
                      bottom: 8,
                      child: Container(
                        width: 3,
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            // **The whole row body is the channel's tap target.** A channel
            // without guide data used to be watchable only by tapping its name
            // cell: every other pixel of its 52 px row did nothing, which is
            // also why the empty stretch read as a broken grid. Taps on a
            // programme cell still win — they sit above this detector — so the
            // bare track (before the first programme, between two, after the
            // last) is what "watch this channel" now covers.
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTapChannel,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: AppColors.line)),
                ),
                child: ClipRect(
                  child: ValueListenableBuilder<double>(
                    valueListenable: hOffset,
                    builder: (context, offset, _) {
                      // Horizontal virtualization: build only the cells whose span
                      // intersects the visible window (+ a buffer). Safe now that
                      // cells aren't focus targets — nothing to strand.
                      const buffer = 240.0;
                      final from = offset - buffer;
                      final to = offset + timelineWidth + buffer;
                      // One clock read per row per frame instead of one per cell —
                      // and it makes currentness consistent across the whole row.
                      final now = DateTime.now();
                      final cells = <Widget>[];
                      // The selected cell is appended last so it paints above any
                      // residual overlap (e.g. the 24px minimum width).
                      Widget? selectedCell;
                      for (var i = 0; i < layouts.length; i++) {
                        final layout = layouts[i];
                        final left = layout.left;
                        final width = layout.width;
                        if (left + width < from || left > to) continue;
                        final p = layout.programme;
                        final cell = Positioned(
                          left: left - offset,
                          width: width,
                          top: 2,
                          bottom: 2,
                          child: _ProgrammeCell(
                            programme: p,
                            semanticsLabel: layout.semanticsLabel,
                            selected: i == selectedIndex,
                            isCurrent:
                                !p.start.isAfter(now) && p.stop.isAfter(now),
                            isPast: !p.stop.isAfter(now),
                            onTap: () => onTapProgramme(p),
                            onLongPress: () => onLongPressProgramme(p),
                          ),
                        );
                        if (i == selectedIndex) {
                          selectedCell = cell;
                        } else {
                          cells.add(cell);
                        }
                      }
                      if (selectedCell != null) cells.add(selectedCell);
                      return Stack(
                        clipBehavior: Clip.hardEdge,
                        children: cells,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A lightweight programme cell — a plain tappable container with a
/// selection-driven highlight. Deliberately *not* a [FocusableCard]: hundreds
/// are laid out per screen, so it carries no focus node, InkWell, Material or
/// implicit animation. Focus/selection lives in the parent grid.
class _ProgrammeCell extends StatelessWidget {
  final Programme programme;

  /// Precomputed by the row (see [_CellLayout]) — the format is pinned by
  /// `test/epg_grid_test.dart`: `'$title, $channel, $hm to $hm, $n of $total'`.
  final String semanticsLabel;
  final bool selected;

  /// Airing state, resolved once per row build from a single clock read rather
  /// than a `DateTime.now()` per cell per frame.
  final bool isCurrent;
  final bool isPast;
  final VoidCallback onTap;

  /// Touch long press: the details dialog (a short tap watches).
  final VoidCallback onLongPress;

  const _ProgrammeCell({
    required this.programme,
    required this.semanticsLabel,
    required this.selected,
    required this.isCurrent,
    required this.isPast,
    required this.onTap,
    required this.onLongPress,
  });

  /// Selected cell fill: a solid accent-tinted lift (not just [AppColors.panelHi]),
  /// so the selection cursor reads clearly from across the room and it's obvious
  /// the D-pad is doing something — the reported "looks like nothing's selected".
  static final Color _selectedFill = Color.alphaBlend(
    AppColors.accent.withValues(alpha: 0.30),
    AppColors.panel,
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      button: true,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        behavior: HitTestBehavior.opaque,
        child: Container(
          decoration: BoxDecoration(
            color: selected ? _selectedFill : AppColors.panel,
            borderRadius: BorderRadius.circular(AppRadius.tile),
            border: Border.all(
              color: selected ? AppColors.accent : AppColors.line,
              width: selected ? 2 : 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                programme.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected || isCurrent
                      ? AppColors.textHi
                      : isPast
                      ? AppColors.textLo
                      : AppColors.textLo.withValues(alpha: 0.8),
                  fontSize: 12,
                  fontWeight: selected
                      ? FontWeight.w700
                      : isCurrent
                      ? FontWeight.w600
                      : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
