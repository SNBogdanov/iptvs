import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/app_database.dart';
import '../data/app_settings_store.dart';
import '../data/diagnostics_log.dart';
import '../data/library_repository.dart';
import '../data/media_order.dart';
import '../data/load_token.dart';
import '../data/net.dart';
import '../sources/source.dart';
import '../sources/refresh_interval.dart';
import '../widgets/routed_focus_node.dart';
import 'media_category_cache.dart';
import 'media_sort.dart';

/// Pseudo-category id for the "Favorites" view (live and media). Not a provider
/// category — it loads the full "All" set and is filtered client-side.
const kFavoritesCategoryId = '__favorites__';

/// Pseudo-category id for the cross-source ("All sources") live Favorites view.
///
/// Unlike [kFavoritesCategoryId] this is **not** a filter over the loaded
/// catalog: its rows come from the cache across every configured source
/// (`GlobalFavoritesController`), so it lists channels the active source has
/// never heard of. Live only — movies/series stay per-source.
const kAllSourcesFavoritesCategoryId = '__favorites_all__';

/// Cap on how many items an automatic (post-load) metadata enrichment pass
/// touches, so a large catalog doesn't fan out into a huge burst of API calls.
const _autoEnrichLimit = 40;

/// One "Continue watching" rail entry: the cached item + its saved position.
class ContinueWatchingEntry {
  final MediaItem item;
  final PlaybackPosition position;

  /// For an episode, the series it belongs to — the name the rail actually
  /// leads with, because [item]'s own title is the *episode* name and a rail of
  /// those reads as a list of unrelated titles.
  ///
  /// Null for movies (where the item title is already the right one) and for an
  /// episode whose season or series row isn't cached, which the view falls back
  /// from rather than showing a blank.
  final String? seriesTitle;

  const ContinueWatchingEntry({
    required this.item,
    required this.position,
    this.seriesTitle,
  });

  /// The name to lead with: the series for an episode, the item otherwise.
  String get displayTitle => seriesTitle ?? item.title;
}

/// Owns one media tab's (movies *or* series) browsing state and the async
/// operations that mutate it — load, paging, search, and metadata enrichment —
/// as a [ChangeNotifier] so the view rebuilds via `ListenableBuilder` instead of
/// a `setState` on the whole screen. Pure derivations (visible-item filtering,
/// the status line, the category list) stay in the screen, which reads these
/// fields; navigation, favorites, and the search text box also stay there.
///
/// Both controllers (movie, series) live for the screen's lifetime, so their
/// state survives switching tabs — the behaviour the old kind-keyed maps had.
class MediaTabController extends ChangeNotifier {
  final ContentKind kind;
  final LibraryRepository repo;

  /// Surfaces an enrichment failure to the user (the screen shows a snackbar);
  /// only used for the explicit "refresh displayed metadata" action.
  final void Function(String message)? onEnrichError;

  /// The source's catalogue refresh schedule, or null when the caller owns no
  /// schedule (tests, embedded pickers).
  ///
  /// **The VOD cache used to have no age at all:** `LibraryRepository.loadMedia`
  /// serves any existing `media_sync` row forever, and the screen's scheduled
  /// refresh only force-refreshed tabs that were *already* open when it ran —
  /// which is almost never the VOD tab, since that check happens right after the
  /// live load. A tab therefore showed the catalogue from the first visit until
  /// the user pressed Reload. With this field, a cached tab whose
  /// `media_sync.synced_at` is older than the interval refreshes itself once,
  /// silently, as soon as it is opened.
  final SourceRefreshInterval? refreshInterval;

  MediaTabController({
    required this.kind,
    required this.repo,
    this.onEnrichError,
    this.refreshInterval,
    AppSettingsStore? store,
  }) : _settings = store ?? const AppSettingsStore(),
       firstFocusNode = RoutedFocusNode('media.${kind.name}.first'),
       scrollController = ScrollController() {
    // Synchronous restore from the boot-time cache: no `await` on the path to
    // the first fetch, so a refresh immediately reloads the selected category
    // and callers that expect `load()` to start synchronously keep working.
    categoryId = cachedMediaCategory(repo.source.id, kind.name);
    // Same cache, same reason: the "hide watched" button is a per-source view
    // preference, and restoring it after the first build would flash the
    // finished titles before hiding them again.
    hideWatched = cachedHideWatched(repo.source.id, kind.name);
  }

  final AppSettingsStore _settings;

  /// Loaded page(s) for the current category (drives paging / "load more").
  MediaLibrarySnapshot? snapshot;

  /// Selected category id, or [kFavoritesCategoryId], or null for "All".
  String? categoryId;

  bool loading = false;
  bool loadingMore = false;
  bool searching = false;
  bool enriching = false;

  /// True after a categories-first cold load: the picker has the provider's
  /// category list but no item catalogue for any category has been fetched
  /// yet. The view shows a "choose a category" prompt instead of claiming the
  /// source has no movies/series.
  bool awaitingCategory = false;

  /// Whether the current `null` category was chosen explicitly ("All
  /// categories"). An explicit All loads the whole catalogue even on a cold
  /// cache; the initial default (null with no remembered choice) only fetches
  /// the category list and waits for the viewer to pick one.
  bool _explicitAll = false;

  /// One silent stale-cache refresh per controller (i.e. per tab per screen):
  /// a failed or superseded refresh must not retry in a loop.
  bool _cacheRefreshAttempted = false;
  String? error;
  ({int done, int total})? enrichmentProgress;

  /// Provider search results (flat, non-paged) and the query they answer.
  List<MediaItem> searchResults = const [];
  String? searchQuery;

  /// Last item played from this tab; autofocused on return when still visible.
  String? lastPlayedId;

  /// How this tab's grid is ordered. Per-tab and session-scoped, like
  /// [categoryId]: switching tabs keeps each one's choice, and a fresh app start
  /// is back to [kDefaultMediaSort] — which is the requested order anyway, so
  /// persisting a preference would only add a question about whose it is (this
  /// device, this profile, or synced to the panel).
  ///
  /// The screen's visible-list memo keys on this, so changing it re-sorts
  /// without touching the snapshot or the database.
  MediaSort sort = kDefaultMediaSort;

  /// The SQL order for [sort], or null where the provider owns the paging.
  ///
  /// `As provided` is null on purpose: there the catalogue is fetched one page
  /// at a time and `loadMore` must ask the **provider** for the next page, not
  /// read a cached window (which does not exist yet).
  MediaOrder? get _orderForSort => switch (sort) {
    MediaSort.providerOrder => null,
    MediaSort.releaseDateDesc => MediaOrder.releaseDateDesc,
    MediaSort.releaseDateAsc => MediaOrder.releaseDateAsc,
    MediaSort.titleAsc => MediaOrder.titleAsc,
    MediaSort.titleDesc => MediaOrder.titleDesc,
  };

  /// First-item focus node (the D-pad "home" of the grid) and the grid's own
  /// scroll controller — per-tab so scroll position is independent.
  final FocusNode firstFocusNode;
  final ScrollController scrollController;

  int _enrichGeneration = 0;
  int _loadGeneration = 0;
  String? _pendingSearch;
  bool _disposed = false;
  LoadToken? _loadToken;

  void _set(VoidCallback fn) {
    if (_disposed) return;
    fn();
    notifyListeners();
  }

  /// The real category to fetch — the Favorites pseudo-category isn't a provider
  /// category, so it loads the full "All" set and is filtered client-side.
  String? get _loadCategory =>
      categoryId == kFavoritesCategoryId ? null : categoryId;

  /// "Continue watching" entries for this tab, newest first: in-progress
  /// movies on the movie tab, in-progress episodes on the series tab.
  List<ContinueWatchingEntry> continueWatching = const [];

  /// Which position kind this tab resumes (episodes drive the series tab).
  ContentKind get _resumeKind =>
      kind == ContentKind.movie ? ContentKind.movie : ContentKind.episode;

  /// Watched fraction (0..1) per in-progress item, keyed by item id — the
  /// progress bar on a poster card. Published by [loadContinueWatching], which
  /// is already the single "what have I started" read: it runs on every
  /// [load], on every return from the player (the position it reflects was just
  /// saved), and after a Remove/Undo.
  ///
  /// **Movie tab only, and that is a property of the data, not a shortcut.** A
  /// row here is one `[PlaybackPosition]`, whose `itemId` is the movie itself —
  /// so the map answers exactly the grid's ids. On the series tab the rows are
  /// *episodes* while the grid lists *series*, and nothing joins them: a series
  /// has no position of its own. Any bar there would have to be an invented
  /// aggregate ("how much of the started episodes you have on average" reads as
  /// "half the show done" when you have watched one of twenty-four), so the
  /// series grid deliberately has no bar and the episodes you are actually in
  /// stay in the rail, which leads with the series name.
  ///
  /// Empty map means "nothing started", which is the common case and draws
  /// nothing at all.
  Map<String, double> resumeProgress = const {};

  /// The largest number of items this tab has revealed for the current dataset.
  ///
  /// A **floor**, not a page counter: `MediaTabView` never lets the display
  /// window shrink below it, so resizing the window smaller cannot unmount an
  /// already-shown card — which is what made the focus jump back to the first
  /// row (the focused node was removed and Flutter re-focused the autofocus
  /// node). Reset on every dataset-replacing operation, where a fresh
  /// arrangement legitimately starts at one screen.
  int shownCountFloor = 0;

  bool hideWatched = false;

  void setHideWatched(bool value) {
    if (hideWatched == value) return;
    _set(() {
      hideWatched = value;
      shownCountFloor = 0;
    });
    // Persisted per source and kind, like the category: "watched" is device
    // local, so the preference belongs to this install, and a viewer who hides
    // finished films on one portal has not necessarily asked for the same on
    // another. Cached synchronously first, so a screen rebuilt around a fresh
    // repository (a profile switch, a source edit) restores it without I/O.
    cacheHideWatched(repo.source.id, kind.name, value);
    unawaited(
      _settings
          .setHideWatchedMedia(repo.source.id, kind.name, value)
          .catchError((Object error) {
            DiagnosticsLog.instance.add(
              'library',
              'hide-watched preference not saved: ${redactText('$error')}',
            );
          }),
    );
  }

  /// Raises [shownCountFloor] to [count]. Called by the view after each build;
  /// never notifies (it changes no rendered state).
  void noteShownCount(int count) {
    if (count > shownCountFloor) shownCountFloor = count;
  }

  /// Rebuild [continueWatching] from the saved positions, resolving ids
  /// against the cached media items (unknown ids — e.g. items whose category
  /// was never cached — are skipped rather than shown title-less).
  ///
  /// Publishes [resumeProgress] immediately afterwards: the rail comes from
  /// `playback_positions`, while the bars merge `watched_media` too (a finished
  /// title has no position row), and a card bar that lagged the rail by a reload
  /// would show a title the rail had already dropped.
  ///
  /// **Never throws.** [load] and the screen start this *unawaited*, so a failed
  /// read had nowhere to go but the zone's uncaught-error handler — an unhandled
  /// async error in the app, and a test failing "after test completion" in CI,
  /// whenever the database closed under a still-queued read. The rail is a
  /// display nicety: a failure keeps what is on screen, is silent once this
  /// controller is disposed (its database going away is then expected), and is
  /// logged otherwise.
  Future<void> loadContinueWatching() async {
    try {
      await _loadContinueWatching();
    } catch (error) {
      if (_disposed) return;
      DiagnosticsLog.instance.add(
        'library',
        'continue-watching unavailable source=${repo.source.name} '
            'error=${error.runtimeType} detail=${redactText('$error')}',
      );
    }
  }

  Future<void> _loadContinueWatching() async {
    final positions = await repo.db.readRecentPositions(repo.source.id);
    if (_disposed) return;
    final wanted = positions.where((p) => p.kind == _resumeKind).toList();
    if (wanted.isEmpty) {
      // The rail is empty, but [resumeProgress] is **not** necessarily: a
      // finished title has no `playback_positions` row (it is deleted at
      // completion) and lives only in `watched_media`, which
      // [_loadResumeProgress] merges in as a full bar. Clearing the map here
      // erased every watched bar the moment the last in-progress title ended —
      // e.g. an auto-advance that finished the film (and whose next-title fetch
      // then failed, so nothing new started) — and the bars only came back once
      // some other title was played. Clear the rail only; let the progress read
      // decide the bars.
      if (continueWatching.isNotEmpty) {
        _set(() => continueWatching = const []);
      }
      await _loadResumeProgress();
      return;
    }
    final ids = [for (final p in wanted) p.itemId];
    // Concurrent, not sequential: two independent reads of the same cache, and
    // this runs on every return from the player.
    final (items, seriesTitles) = await (
      repo.db.readMediaItemsByIds(repo.source.id, _resumeKind, ids),
      _seriesTitles(ids),
    ).wait;
    if (_disposed) return;
    final byId = {for (final item in items) item.id: item};
    _set(() {
      continueWatching = [
        for (final position in wanted)
          if (byId[position.itemId] case final item?)
            ContinueWatchingEntry(
              item: item,
              position: position,
              seriesTitle: seriesTitles[position.itemId],
            ),
      ];
    });
    // **After** the rail, deliberately, and this ordering is the point rather
    // than a convenience. [load] calls this unawaited on every load, so an
    // extra round trip *before* the rail would push the rail's own publish one
    // tick later - and the grid bars would then arrive later still. The rail is
    // what the user sees first on a return from the player, so it keeps the
    // await depth it always had; the bar is an additive publish guarded by
    // [mapEquals], which costs nothing when the fraction has not moved.
    await _loadResumeProgress();
  }

  /// The grid's per-title fractions, read once per [loadContinueWatching].
  ///
  /// Fails soft: a bar missing is a card with no progress line, which is
  /// exactly what it looked like before this existed - while letting a failed
  /// read throw would take the rail down with it, since it runs in the same
  /// unawaited call from [load].
  ///
  /// A **finished** title has no position row (it was cleared at
  /// [AppDatabase.kFinishedFraction]), so it cannot come out of
  /// [AppDatabase.readPlaybackProgress] - but being finished is precisely the
  /// case this map exists for. Its `watched_media` mark ([AppDatabase.readWatchedIds])
  /// is merged in as a full bar (1.0), because [savePlaybackPosition] clears the
  /// mark whenever a new in-progress session starts: a card's bar always
  /// describes the film's *current* state, progress or done, and never both.
  ///
  /// **Movie tab only.** Not because episodes have no progress - they do, this
  /// read answers them fine - but because those keys are *episode* ids while that
  /// tab's grid lists *series*, so not one of them can match a card. An
  /// always-populated-but-unmatchable map is worse than an empty one: it looks
  /// like the feature is working there and invites someone to "fix" it with an
  /// invented aggregate later.
  Future<void> _loadResumeProgress() async {
    Map<String, double> progress;
    try {
      if (_resumeKind != ContentKind.movie) {
        progress = const <String, double>{};
      } else {
        progress = await repo.db.readPlaybackProgress(
          repo.source.id,
          _resumeKind,
        );
        for (final id in await repo.db.readWatchedIds(
          repo.source.id,
          _resumeKind,
        )) {
          progress[id] = 1.0;
        }
        // An ignored title (marked on the error panel) counts as done here too:
        // it is not offered again, so it must not appear as "unwatched" or be
        // picked by "jump to first unwatched". It is not in `watched_media` —
        // see `AppDatabase.markMediaIgnored` — so the union happens here.
        for (final id in await repo.db.readIgnoredIds(
          repo.source.id,
          _resumeKind,
        )) {
          progress[id] = 1.0;
        }
      }
    } catch (error) {
      DiagnosticsLog.instance.add(
        'library',
        'resume progress unavailable: ${redactText('$error')}',
      );
      return;
    }
    if (_disposed || mapEquals(progress, resumeProgress)) return;
    _set(() => resumeProgress = progress);
  }

  /// Series names for the rail's episodes, or an empty map.
  ///
  /// Only the series tab has ancestors to resolve; the movie tab's item title
  /// is already the one to show.
  ///
  /// **Fails soft**, and separately from the item read it runs beside: this is
  /// a display nicety, and losing it degrades to the episode title — which is
  /// what the rail showed before the lookup existed. Letting it throw would
  /// take the whole rail down (and, through `.wait`, as a `ParallelWaitError`
  /// that says nothing about which half failed) for a missing label.
  Future<Map<String, String>> _seriesTitles(List<String> ids) async {
    if (_resumeKind != ContentKind.episode) return const {};
    try {
      return await repo.db.readSeriesTitlesForEpisodes(repo.source.id, ids);
    } catch (error) {
      DiagnosticsLog.instance.add(
        'library',
        'continue-watching series titles unavailable: ${redactText('$error')}',
      );
      return const {};
    }
  }

  /// Drops one entry from "Continue watching" — clears its saved resume
  /// position so it won't reappear, and updates the in-memory list
  /// immediately rather than waiting on a full [loadContinueWatching] reload.
  Future<void> removeFromContinueWatching(ContinueWatchingEntry entry) async {
    final id = entry.item.id;
    // Both halves, in memory, before the write: a bar that outlives the rail
    // entry it belongs to would offer to resume a title the rail just dropped.
    _set(() {
      continueWatching = continueWatching
          .where((e) => e.item.id != id)
          .toList();
      resumeProgress = Map.of(resumeProgress)..remove(id);
    });
    await repo.db.clearPlaybackPosition(
      repo.source.id,
      entry.position.kind,
      entry.item.id,
    );
  }

  /// Puts back an entry [removeFromContinueWatching] just dropped, for the
  /// Undo action on its snackbar.
  ///
  /// Removal is otherwise unconfirmed and irreversible — a ~19 px control (now
  /// a 44 px target) sitting directly under a tile whose tap starts playback —
  /// so the mis-tap needs a way back. Restoring the row locally as well as the
  /// DB position keeps the rail identical to what the user was looking at,
  /// rather than making them wait for the next [loadContinueWatching].
  Future<void> restoreContinueWatching(ContinueWatchingEntry entry) async {
    await repo.db.savePlaybackPosition(
      repo.source.id,
      entry.position.kind,
      entry.item.id,
      position: entry.position.position,
      duration: entry.position.duration,
    );
    await loadContinueWatching();
  }

  Future<void> load({
    bool forceRefresh = false,
    bool silent = false,
    bool allowCategoriesOnly = true,
  }) async {
    final gen = ++_loadGeneration;
    // A newer load supersedes any still-running one — cancel its token so it
    // stops writing to the cache once this one has started.
    _loadToken?.cancel();
    final token = LoadToken();
    _loadToken = token;
    final categoryToLoad = _loadCategory;
    // Categories-first cold load: fetch the provider's category list and let
    // the viewer pick a category instead of downloading the whole catalogue
    // first. Cache hits still return their items immediately, and sources with
    // no categories fall through to the normal item fetch.
    final categoriesOnlyRequest =
        allowCategoriesOnly &&
        categoryId == null &&
        !_explicitAll &&
        (snapshot == null || snapshot!.items.isEmpty);
    if (!silent) {
      _set(() {
        _cancelEnrich();
        loading = true;
        loadingMore = false;
        searching = false;
        error = null;
        awaitingCategory = false;
        shownCountFloor = 0;
      });
    }
    unawaited(loadContinueWatching());
    try {
      repo.loadToken = token;
      final snap = await retryTransientNetworkOperation(
        () => repo.loadMedia(
          kind,
          categoryId: categoryToLoad,
          forceRefresh: forceRefresh,
          loadAll: sort != MediaSort.providerOrder,
          categoriesOnly: categoriesOnlyRequest,
          order: _orderForSort,
        ),
        onRetry: (error, nextAttempt) {
          DiagnosticsLog.instance.add(
            'library',
            'retrying ${kind.name} source load attempt=$nextAttempt '
                'reason=${error.runtimeType}',
          );
        },
      );
      if (_disposed || gen != _loadGeneration) return;
      final needsCategory =
          categoriesOnlyRequest &&
          snap.items.isEmpty &&
          snap.categories.isNotEmpty;
      DiagnosticsLog.instance.add(
        'library',
        'loaded ${kind.name} source=${repo.source.name} items=${snap.items.length} categories=${snap.categories.length} category=${categoryToLoad ?? '<all>'} force=$forceRefresh cache=${snap.fromCache} pages=${snap.loadedPages}/${snap.totalPages} awaitingCategory=$needsCategory',
      );
      _set(() {
        snapshot = snap;
        loading = false;
        awaitingCategory = needsCategory;
      });
      if (needsCategory) return;
      _maybeAutoRefreshCache(snap, forceRefresh: forceRefresh);
      if (repo.autoEnrichMetadata) {
        unawaited(_enrich(snap.items, maxItems: _autoEnrichLimit));
      }
    } catch (e) {
      final message = sourceLoadErrorMessage(e);
      if (_disposed || gen != _loadGeneration) return;
      // See LiveController.load: the friendly message is a bucket, so the
      // exception's own text (status + URL) goes in redacted beside it.
      DiagnosticsLog.instance.add(
        'library',
        '${kind.name} source load failed source=${repo.source.name} '
            'reason=${e.runtimeType} message=$message '
            'detail=${redactText(e.toString())}',
      );
      _set(() {
        error = message;
        loading = false;
        awaitingCategory = false;
      });
    }
  }

  /// Refreshes this tab's cached catalogue once when it has aged past the
  /// source's [refreshInterval].
  ///
  /// This is the VOD half of the schedule in `refresh_interval.dart`. `load`
  /// serves any existing `media_sync` row regardless of age, and the screen's
  /// `_maybeAutoRefresh` only forces tabs that were already open when it ran
  /// (checked right after the live load, so normally not the VOD tab) — a tab
  /// therefore kept its first-visit catalogue until Reload. The refresh is
  /// **silent**: the cached grid stays on screen and is replaced when the new
  /// one lands, exactly like the live catalogue's background refresh.
  void _maybeAutoRefreshCache(
    MediaLibrarySnapshot snap, {
    required bool forceRefresh,
  }) {
    if (forceRefresh || !snap.fromCache || _cacheRefreshAttempted) return;
    final interval = refreshInterval;
    if (interval == null || _disposed) return;
    final due = planSourceRefresh(interval, snap.syncedAt, DateTime.now());
    DiagnosticsLog.instance.add(
      'library',
      'media refresh check kind=${kind.name} source=${repo.source.name} '
          'interval=${interval.storageValue} '
          'last=${snap.syncedAt?.toIso8601String() ?? 'never'} due=$due',
    );
    if (!due) return;
    _cacheRefreshAttempted = true;
    unawaited(load(forceRefresh: true, silent: true));
  }

  Future<void> loadMore() async {
    if (loadingMore) return;
    if (loading) return;
    final gen = _loadGeneration;
    final categoryToLoad = _loadCategory;
    final existingIds = {
      for (final item in snapshot?.items ?? const <MediaItem>[]) item.id,
    };
    _set(() {
      _cancelEnrich();
      loadingMore = true;
      error = null;
    });
    try {
      // Subordinate op: reuse the current token rather than minting a new
      // one — it doesn't bump `_loadGeneration`, so it isn't itself a fresh
      // dataset load, just an extension of the one already in flight.
      repo.loadToken = _loadToken;
      // Two kinds of "more" live here: the next **cached window** (a sorted tab
      // already holds the whole catalogue in SQL) and the next **provider
      // page** (the As-provided mode, which never fetched the rest). The first
      // is a read, the second is a fetch — one entry point, opposite costs.
      final lazy = snapshot?.hasMoreItems == true;
      final snap = await repo.loadMoreMedia(
        kind,
        categoryId: categoryToLoad,
        order: lazy ? _orderForSort : null,
        offset: lazy ? snapshot!.items.length : 0,
      );
      if (_disposed || gen != _loadGeneration) return;
      DiagnosticsLog.instance.add(
        'library',
        'load more ${kind.name} source=${repo.source.name} items=${snap.items.length} category=${categoryToLoad ?? '<all>'} pages=${snap.loadedPages}/${snap.totalPages}',
      );
      _set(() {
        final previous = snapshot;
        // Lazy windows arrive one at a time and are appended; a provider page
        // already carries the fetched set, so it replaces.
        snapshot = lazy && previous != null
            ? snap.copyWith(items: [...previous.items, ...snap.items])
            : snap;
        loadingMore = false;
      });
      if (repo.autoEnrichMetadata) {
        final newlyLoaded = snap.items
            .where((item) => !existingIds.contains(item.id))
            .toList();
        unawaited(_enrich(newlyLoaded, maxItems: _autoEnrichLimit));
      }
    } catch (e) {
      if (_disposed || gen != _loadGeneration) return;
      _set(() {
        error = sourceLoadErrorMessage(e);
        loadingMore = false;
      });
    }
  }

  Future<void> search(String query) async {
    _pendingSearch = query;
    final gen = _loadGeneration;
    final categoryToLoad = _loadCategory;
    _set(() {
      _cancelEnrich();
      searching = true;
      loadingMore = false;
      error = null;
    });
    try {
      final results = await repo.searchMedia(
        kind,
        query,
        categoryId: categoryToLoad,
      );
      // A newer keystroke superseded this search — drop the stale result.
      if (_disposed || _pendingSearch != query || gen != _loadGeneration) {
        return;
      }
      DiagnosticsLog.instance.add(
        'library',
        'search ${kind.name} source=${repo.source.name} query="$query" results=${results.length} category=${categoryToLoad ?? '<all>'}',
      );
      _set(() {
        searchResults = results;
        searchQuery = query;
        searching = false;
      });
      if (repo.autoEnrichMetadata) {
        unawaited(_enrich(results, maxItems: _autoEnrichLimit));
      }
    } catch (e) {
      if (_disposed || _pendingSearch != query || gen != _loadGeneration) {
        return;
      }
      _set(() {
        error = sourceLoadErrorMessage(e);
        searching = false;
      });
    }
  }

  /// Clear an active search (query dropped below the 2-char threshold).
  void clearSearch() {
    _pendingSearch = null;
    _set(() {
      _cancelEnrich();
      searching = false;
      searchResults = const [];
      searchQuery = null;
    });
  }

  /// Switch category: reset any search and reload from the provider.
  ///
  /// [explicitAll] distinguishes the user picking "All categories" in the
  /// picker (which must download the full catalogue) from an internal reset
  /// back to the default state (which only refreshes the category list).
  Future<void> setCategory(String? value, {bool explicitAll = true}) async {
    _explicitAll = explicitAll && value == null;
    _set(() {
      categoryId = value;
      _pendingSearch = null;
      searchResults = const [];
      searchQuery = null;
    });
    unawaited(_persistCategory(value));
    await load();
  }

  /// Remembers the browsed category across restarts and source reloads. Failure
  /// is silent: a preference is not worth surfacing, and the next start simply
  /// falls back to "All".
  Future<void> _persistCategory(String? value) async {
    cacheMediaCategory(repo.source.id, kind.name, value);
    try {
      await _settings.setMediaCategory(repo.source.id, kind.name, value);
    } catch (_) {}
  }

  /// If currently viewing Favorites, fall back to "All" (used when the last
  /// favorite is removed and the view would otherwise be empty/unselectable).
  void resetFavoritesCategoryToAll() {
    if (categoryId == kFavoritesCategoryId) {
      _set(() => categoryId = null);
      unawaited(_persistCategory(null));
    }
  }

  void setLastPlayed(String id) {
    lastPlayedId = id; // no rebuild needed; read on next build
  }

  /// Reorder this tab's grid. Purely a display change — the snapshot, the
  /// database rowids and the catalog order it *came* in are untouched, so this
  /// needs no reload and cannot disturb Favorites' catalog-derived order.
  ///
  /// Idempotent: a repeat of the current mode is dropped rather than published,
  /// so a caller that ever ends up on a rebuild path can't re-sort the whole
  /// grid per frame.
  void setSort(MediaSort value) {
    if (sort == value) return;
    _set(() {
      sort = value;
      shownCountFloor = 0;
    });
    // A sort change re-orders a **paged** catalogue in SQL, so the loaded window
    // is no longer the first page of the new order — reload it. The read behind
    // this is a cached window, not a fetch, so the cost is one query; the
    // provider's own order still comes back through the same path when the tab
    // is in `providerOrder`.
    if (snapshot != null && !awaitingCategory) unawaited(load());
  }

  /// Explicit "refresh displayed metadata" action over the given visible items.
  Future<void> enrichVisible(List<MediaItem> visible) =>
      _enrich(visible, showErrors: true);

  void cancelEnrich() => _set(_cancelEnrich);

  void _cancelEnrich() {
    _enrichGeneration++;
    enriching = false;
    enrichmentProgress = null;
  }

  Future<void> _enrich(
    List<MediaItem> items, {
    bool showErrors = false,
    int? maxItems,
  }) async {
    final generation = ++_enrichGeneration;
    final targets = items
        .where(
          (item) =>
              item.kind == ContentKind.movie ||
              item.kind == ContentKind.series ||
              item.kind == ContentKind.episode,
        )
        .take(maxItems ?? items.length)
        .toList();
    if (targets.isEmpty) return;
    _set(() {
      enriching = true;
      enrichmentProgress = (done: 0, total: targets.length);
    });
    var done = 0;
    try {
      const chunkSize = 20;
      for (var start = 0; start < targets.length; start += chunkSize) {
        if (_enrichGeneration != generation) return;
        final chunk = targets.skip(start).take(chunkSize).toList();
        final enriched = await repo.enrichMediaMetadata(chunk);
        if (_disposed || _enrichGeneration != generation) return;
        done += chunk.length;
        final enrichedById = {for (final item in enriched) item.id: item};
        _set(() {
          _replaceItems(enrichedById);
          enrichmentProgress = (done: done, total: targets.length);
        });
        await Future<void>.delayed(Duration.zero);
      }
      if (_disposed || _enrichGeneration != generation) return;
      _set(() {
        enriching = false;
        enrichmentProgress = null;
      });
    } catch (e) {
      if (_disposed || _enrichGeneration != generation) return;
      _set(() => enriching = false);
      if (showErrors) {
        onEnrichError?.call(
          'Metadata enrichment failed. ${sourceLoadErrorMessage(e)}',
        );
      }
    }
  }

  /// Replace items in place across the loaded snapshot and search results (used
  /// by enrichment and after opening an item fetches fuller details).
  void replaceItems(Map<String, MediaItem> replacements) =>
      _set(() => _replaceItems(replacements));

  void _replaceItems(Map<String, MediaItem> replacements) {
    if (replacements.isEmpty) return;
    final snap = snapshot;
    if (snap != null) {
      snapshot = snap.copyWith(
        items: [for (final item in snap.items) replacements[item.id] ?? item],
      );
    }
    if (searchResults.isNotEmpty) {
      searchResults = [
        for (final item in searchResults) replacements[item.id] ?? item,
      ];
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _loadToken?.cancel();
    firstFocusNode.dispose();
    scrollController.dispose();
    super.dispose();
  }
}
