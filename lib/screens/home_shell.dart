import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/app_database.dart';
import '../data/app_settings_store.dart';
import '../data/cloud_auto_sync.dart';
import '../data/cloud_profile_refresh.dart';
import '../data/cloud_runtime.dart';
import '../data/cloud_sync.dart';
import '../data/distribution_channel.dart';
import '../data/library_repository.dart';
import '../data/last_channel_store.dart';
import '../data/local_profile_store.dart';
import '../data/mdblist_client.dart';
import '../data/metadata_config.dart';
import '../data/metadata_provider.dart';
import '../data/source_store.dart';
import '../data/settings_auto_sync.dart';
import '../data/source_identity_migration.dart';
import '../data/tmdb_client.dart';
import '../data/tvdb_client.dart';
import '../data/update_installer.dart';
import '../data/update_service.dart';
import '../data/update_store.dart';
import '../sources/m3u_upgrade.dart';
import '../sources/source.dart';
import '../sources/source_config.dart';
import '../theme.dart';
import '../widgets/profile_avatar.dart';
import 'channel_list_screen.dart';
import 'cloud_sync_screen.dart';
import 'legal_screen.dart';
import 'settings_screen.dart';
import 'profile_pick_screen.dart';
import 'sources_screen.dart';
import 'update_flow.dart';

/// Top-level shell: resolves the active source, builds its repository, and
/// shows the channel list — or an empty state when nothing is configured.
class HomeShell extends StatefulWidget {
  final AppDatabase db;
  final SourceStore store;
  const HomeShell({super.key, required this.db, required this.store});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  SourceConfig? _config;
  Source? _source;
  List<MetadataProvider> _metadataProviders = const [];
  LibraryRepository? _repo;
  bool _loading = true;

  /// The [MetadataConfig] the current [_repo] was built with, so `_loadActive`
  /// can tell a settings-only source edit (reuse the repository) from a metadata
  /// edit (rebuild it — its providers are `final`).
  MetadataConfig? _metadataConfig;

  /// Sources replaced by a settings-only edit, waiting to be closed.
  ///
  /// `dispose()` force-closes a source's HTTP client, and an in-flight channel
  /// load or guide fetch still holds the repository that was reading through it
  /// — retiring one immediately would abort that work and, unlike the full
  /// rebuild (where the child starts a fresh load straight after), nothing
  /// would be there to replace it. So a reused repository's old source is
  /// parked here and closed on the next rebuild or on teardown, which is prompt
  /// enough: an idle source costs a keep-alive socket and nothing else.
  final List<Source> _retiredSources = [];
  bool Function(KeyEvent event)? _keyboardLogger;
  bool _updateResumeActive = false;

  /// Background favorites sync; null when the build has no cloud config or
  /// this device isn't paired to a profile.
  CloudAutoSync? _cloudAutoSync;

  /// Background watch-state sync (resume points / watched marks). Separate
  /// instance because its rhythm is different: a 30-second ticket instead of a
  /// 5-second debounce, plus the player's explicit "stopped watching" signal.
  CloudAutoSync? _watchAutoSync;

  // Active profile info for the avatar — loaded after the main source load.
  // Local profile first (most-recently-selected), cloud profile as fallback.
  String? _profileName;
  int _profileColorIndex = 0;
  int _loadActiveGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    assert(() {
      _installKeyboardLogger();
      return true;
    }());
    // The auto-sync is started from `_loadActive`, which also re-binds it when
    // the profile changes — starting it here as well would race that.
    _loadActive();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _resumePendingThenCheck(),
    );
  }

  /// Keeps favorites in step with the paired profile without a manual Push.
  ///
  /// Silent by design: it only runs when the build has cloud config *and* this
  /// device is paired to a profile, and every failure is logged rather than
  /// surfaced — the app is fully usable offline, and a sync that cannot reach
  /// the server is not an error the user needs to act on.
  /// The profile [_cloudAutoSync] is bound to, so a re-check can tell whether
  /// it still targets the right one.
  String? _cloudAutoSyncProfileId;

  bool _cloudAutoSyncStarting = false;

  /// Cloud profiles whose one-time "empty device" pull has already run (or is
  /// running) in this session. Prevents every `_loadActive` from re-fetching an
  /// empty profile.
  final Set<String> _cloudBootstrapAttempts = <String>{};

  /// A freshly paired device has no local sources, but the profile in the
  /// cloud may already have them (a reinstall, or a TV paired from a phone).
  /// Pull once before the home screen decides to show "add a source".
  ///
  /// Deliberately only when the local store is **empty**: an existing device
  /// with sources must never have them replaced by a background pull; that is
  /// what the explicit Pull button on the cloud screen is for.
  Future<void> _pullCloudIfEmpty() async {
    if (!CloudRuntime.hasServer) return;
    try {
      final sync = CloudSync(db: widget.db);
      if (!sync.hasSession) return;
      if (!await sync.isPaired()) return;
      if ((await widget.store.list()).isNotEmpty) return;

      var profileId = await sync.activeProfileId();
      if (profileId == null) {
        final profiles = await sync.listProfiles();
        if (profiles.isEmpty) return;
        profileId = profiles.first.id;
        try {
          await sync.setProfile(profileId);
        } catch (_) {
          // The pull can still target it explicitly.
        }
      }
      if (!_cloudBootstrapAttempts.add(profileId)) return;

      try {
        await sync.pullSources(widget.store, profileId);
        await sync.pullMetadata(widget.store, profileId);
        await sync.pullFavorites(widget.store, profileId);
        await sync.pullWatchState(widget.store, profileId);
      } catch (_) {
        // Offline / server error: allow a retry on the next load.
        _cloudBootstrapAttempts.remove(profileId);
        return;
      }
      unawaited(SettingsAutoSync.reconcile());
    } catch (_) {
      // Best effort: an unpaired or offline device simply keeps the empty
      // state and the manual cloud screen.
    }
  }

  /// The network half of a profile switch, run **after** the handover.
  ///
  /// The picker used to do this before it popped: sources were replaced first
  /// and the identity (and the home screen) only caught up when the last pull
  /// finished — minutes on a slow link, behind a spinner, with the app
  /// insisting it was still in the previous profile. Now the switch is local and
  /// this runs here: tell the server which profile the device is on, pull its
  /// sources/metadata/favourites/watch state, then reload so the list reflects
  /// the cloud copy.
  ///
  /// Fails quietly: the snapshot the picker restored is a complete profile, so
  /// an offline switch is a working switch with slightly older data.
  Future<void> _refreshCloudProfile() async {
    if (!CloudRuntime.hasServer) return;
    if (_cloudRefreshRunning) return;
    _cloudRefreshRunning = true;
    try {
      final sync = CloudSync(db: widget.db);
      // The keychain, not the server: `activeProfileId` asks the server and
      // would answer with the profile *before* the switch until the call below
      // lands.
      final profileId = await sync.cachedProfileId();
      if (profileId == null) return;
      try {
        await sync.setProfile(profileId);
      } catch (_) {
        // Offline: the pulls still target the id explicitly; the next switch or
        // cloud-screen entry tells the server.
      }
      await sync.pullSources(widget.store, profileId);
      await sync.pullMetadata(widget.store, profileId);
      await sync.pullFavorites(widget.store, profileId);
      await sync.pullWatchState(widget.store, profileId);
      unawaited(SettingsAutoSync.reconcile());
      if (!mounted) return;
      await _loadActive();
    } catch (_) {
      // A dead network leaves the restored snapshot in place.
    } finally {
      _cloudRefreshRunning = false;
    }
  }

  /// One refresh at a time: `_loadActive` can fire again (a source change
  /// landing while this runs) and two pulls would race `setAll`.
  bool _cloudRefreshRunning = false;

  Future<void> _startCloudAutoSync() async {
    if (!CloudRuntime.hasServer) return;
    // Re-entrancy guard: this is fired unawaited from `_loadActive`, and two
    // overlapping loads (a source change landing during a profile switch)
    // would otherwise both get past the profile check and build two services
    // listening to the same stream — every local change then pushed twice.
    if (_cloudAutoSyncStarting) return;
    _cloudAutoSyncStarting = true;
    try {
      await _bindCloudAutoSync();
    } finally {
      _cloudAutoSyncStarting = false;
    }
  }

  Future<void> _bindCloudAutoSync() async {
    final sync = CloudSync(db: widget.db);
    final profileId = await sync.activeProfileId();
    if (!mounted) return;

    // Already bound to this profile — nothing to do. This runs from
    // `_loadActive`, which also fires on every *source* change, so the common
    // case must be free.
    if (_cloudAutoSync != null &&
        _watchAutoSync != null &&
        _cloudAutoSyncProfileId == profileId) {
      return;
    }

    if (_cloudAutoSync case final previous?) {
      // Send what the *previous* profile accumulated before letting go of it.
      // The favorites outbox is profile-scoped, so this flush can only see (and
      // push) that profile's own rows — it is about not losing the last few
      // toggles, not about keeping them out of the new profile.
      await previous.flush();
      await previous.dispose();
      _cloudAutoSync = null;
      _cloudAutoSyncProfileId = null;
    }
    if (_watchAutoSync case final previous?) {
      await previous.flush();
      await previous.dispose();
      _watchAutoSync = null;
    }

    // Unpaired, or the device has no profile yet. Re-checked on every
    // `_loadActive`, so pairing from the cloud screen starts the sync on return
    // rather than at the next launch.
    if (profileId == null || !mounted) return;

    _cloudAutoSyncProfileId = profileId;
    _cloudAutoSync = CloudAutoSync(
      pull: () => sync.pullFavorites(widget.store, profileId),
      push: () => sync.pushFavoritesDelta(widget.store, profileId),
      changes: widget.db.favoritesChanged,
    );
    // Watch state is pushed on a ticket, not a plain debounce: a playing title
    // writes a position every 30 seconds, so a window that restarts on each
    // write would never fire. See [CloudAutoSync.ticketExtend]. The player's
    // stop/step/exit signal flushes it immediately; app teardown does the same.
    _watchAutoSync = CloudAutoSync(
      pull: () => sync.pullWatchState(widget.store, profileId),
      push: () => sync.pushWatchDelta(widget.store, profileId),
      changes: widget.db.watchChanged,
      flushRequests: widget.db.watchSyncRequested,
      debounce: const Duration(seconds: 30),
      ticketExtend: const Duration(seconds: 1),
      retryDelay: const Duration(seconds: 60),
    );
    await _cloudAutoSync!.start();
    await _watchAutoSync!.start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Send pending favorite changes before the process can be killed: on
    // Android a backgrounded app may never get another turn, and a change
    // sitting out its debounce would then wait for the next launch.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_cloudAutoSync?.flush() ?? Future<void>.value());
      // A position sitting out its 30-second ticket would otherwise wait for
      // the next launch — on Android a backgrounded app may never get another
      // turn.
      unawaited(_watchAutoSync?.flush() ?? Future<void>.value());
      // Preferences sitting in their two-second debounce would otherwise wait
      // for the next launch.
      unawaited(SettingsAutoSync.pushNow());
      // The one moment a checkpoint is guaranteed to be able to run: the
      // screen is off, nothing is reading pages, and `journal_size_limit`
      // then truncates the WAL instead of leaving a 278 MB scan for the next
      // launch.
      unawaited(widget.db.checkpointWal());
      return;
    }
    if (state != AppLifecycleState.resumed || !mounted) return;
    // Another device may have changed favorites or progress while this one was
    // away.
    unawaited(_cloudAutoSync?.pullNow() ?? Future<void>.value());
    unawaited(_watchAutoSync?.pullNow() ?? Future<void>.value());
    unawaited(SettingsAutoSync.reconcile());
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumePendingUpdate());
  }

  Future<void> _resumePendingThenCheck() async {
    final handled = await _resumePendingUpdate();
    if (!handled && mounted) await _maybeCheckForUpdate();
  }

  Future<bool> _resumePendingUpdate() async {
    if (_updateResumeActive) return true;
    if (!mounted) return false;
    _updateResumeActive = true;
    try {
      return await resumePendingUpdate(context);
    } finally {
      _updateResumeActive = false;
    }
  }

  /// Throttled boot-time update check. Runs only on the release platforms
  /// (Android/Windows/Linux AppImage) where an in-app install is possible, and only if we
  /// haven't checked recently. [runUpdateCheck] prompts (respecting the
  /// skipped-version preference) and records the check time.
  Future<void> _maybeCheckForUpdate() async {
    // A **developer build** has no updater of its own, but it still belongs on
    // the release line: check the published release (the same version counts —
    // `releaseInstallAllowed` allows equality) and offer the handover. Gating
    // this on `directUpdaterEnabled` meant a side-loaded iteration build never
    // checked anything at all.
    final devBuild = DistributionConfig.devBuild;
    if (!devBuild && !DistributionConfig.directUpdaterEnabled) return;
    if (!UpdateInstaller.isSupported) return;
    const store = UpdateStore();
    if (!shouldAutoCheck(await store.lastCheck(), DateTime.now())) return;
    if (!mounted) return;
    if (devBuild) {
      await runReleaseInstall(context, manual: false, store: store);
      return;
    }
    await runUpdateCheck(context, manual: false, store: store);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_keyboardLogger case final logger?) {
      HardwareKeyboard.instance.removeHandler(logger);
      _keyboardLogger = null;
    }
    unawaited(_cloudAutoSync?.dispose() ?? Future<void>.value());
    _cloudAutoSync = null;
    // Best-effort last send: the process may not outlive this widget, but if it
    // does, the queued position must not wait for another launch. Disposing
    // only after the flush keeps the push itself alive; `dispose` merely stops
    // new triggers.
    if (_watchAutoSync case final watch?) {
      unawaited(watch.flush().whenComplete(watch.dispose));
      _watchAutoSync = null;
    }
    _cloudAutoSyncProfileId = null;
    for (final retired in _retiredSources) {
      unawaited(retired.dispose());
    }
    _retiredSources.clear();
    _source?.dispose();
    for (final provider in _metadataProviders) {
      provider.close();
    }
    super.dispose();
  }

  void _installKeyboardLogger() {
    bool logger(KeyEvent event) {
      final focus = FocusManager.instance.primaryFocus;
      final focusLabel =
          focus?.debugLabel ??
          focus?.context?.widget.runtimeType.toString() ??
          'none';
      final keyLabel = event.logicalKey.keyLabel.isNotEmpty
          ? event.logicalKey.keyLabel
          : (event.logicalKey.debugName ?? event.logicalKey.keyId.toString());
      debugPrint(
        '[iptvs.keys] type=${event.runtimeType} logical=$keyLabel '
        'physical=${event.physicalKey.debugName ?? event.physicalKey.usbHidUsage.toString()} '
        'focus=$focusLabel',
      );
      return false;
    }

    _keyboardLogger = logger;
    HardwareKeyboard.instance.addHandler(logger);
  }

  Future<void> _loadActive() async {
    final gen = ++_loadActiveGeneration;
    // A paired device with an empty local source list has nothing to show yet;
    // pull the profile once before the screen says "add a source". Bounded so a
    // dead network cannot hold the first frame indefinitely.
    try {
      await _pullCloudIfEmpty().timeout(const Duration(seconds: 20));
    } catch (_) {
      // The local/empty path continues; a retry happens on the next load.
    }
    // Favorites belong to the profile **and** to the source. The profile half
    // lives on the database (every star, the player, the guide and the
    // cross-source list read the bound profile), so every load re-binds it —
    // a profile switch has to repoint it before anything is drawn, or the new
    // profile would see the old one's stars. Deliberately *after* the boot pull
    // above, which is what caches the cloud profile on a fresh pairing. Cheap:
    // two keychain reads and an early return when nothing changed.
    final favoritesProfileChanged = await widget.db.bindFavoritesProfile(
      await LastChannelStore.localProfileKey(),
    );
    if (!mounted || gen != _loadActiveGeneration) return;
    // A profile switch handed over before telling the server or pulling its
    // data; that is this flag. Runs after the UI is up and reloads when it
    // lands (see [_refreshCloudProfile]).
    if (takeCloudProfileRefresh()) unawaited(_refreshCloudProfile());
    final cfg = await widget.store.activeConfig();
    if (cfg != null) await migrateSourceIdentity(widget.db, cfg);
    final metadata = await widget.store.metadataConfig();
    // The per-source enrichment switch is ANDed with the global one. It is a
    // constructor argument on the repository, so a flip must rebuild it — the
    // `reusable` predicate below compares this against the repository it
    // already holds rather than leaving a stale flag in flight.
    final wantsEnrich = metadata.autoEnrich && (cfg?.enrichMetadata ?? true);

    // A settings-only edit — a hidden category, a catch-up override, a renamed
    // label, the Xtream direct-URL/extension levers — leaves every cached
    // catalog row correct, because those keys are read at play time or by the
    // UI and never while building the rows. `ChannelListScreen` reloads the
    // whole catalog whenever it is handed a *different* `LibraryRepository`, so
    // rebuilding one here is what made leaving the sources screen take as long
    // as a cold start. Hand the new settings to the repository already in
    // flight instead and keep its identity.
    //
    // Both halves have to match: the source decides the catalog, and the
    // metadata providers are `final` on the repository, so a changed metadata
    // config still needs the rebuild below (and must not leave the providers
    // this repository holds closed).
    final repo = _repo;
    final reusable =
        repo != null &&
        cfg != null &&
        // A different favorites profile means every in-memory favorites set
        // (the channel list's stars, the global Favorites category) belongs to
        // the profile that was just left — the repository has to be rebuilt so
        // the list re-reads them.
        !favoritesProfileChanged &&
        _config != null &&
        _config!.hasSameCatalogInputs(cfg) &&
        _metadataConfig != null &&
        _metadataConfig!.sameConfiguration(metadata) &&
        repo.autoEnrichMetadata == wantsEnrich;
    if (reusable) {
      // The common case by far: a hidden category, an aspect or buffer choice,
      // the resume preference. None of those reach the built [Source], so the
      // repository keeps the one it has — nothing to swap, nothing to retire,
      // and nothing that could abort an in-flight load.
      if (_config!.sameSourceInputs(cfg)) {
        if (!mounted || gen != _loadActiveGeneration) return;
        setState(() {
          _config = cfg;
          _loading = false;
        });
        _loadProfileInfo();
        unawaited(_startCloudAutoSync());
        unawaited(_maybeUpgradeM3uSource(cfg));
        return;
      }
      // A catch-up override or an Xtream lever moved: the cached catalog is
      // still valid, but the source has to be rebuilt to carry the new value.
      final src = cfg.build();
      if (!mounted || gen != _loadActiveGeneration) {
        await src.dispose();
        return;
      }
      final previous = repo.source;
      // Swap first: the repository must never be left pointing at a disposed
      // source. The previous one is *retired*, not disposed — see
      // [_retiredSources].
      repo.source = src;
      setState(() {
        _config = cfg;
        _source = src;
        _loading = false;
      });
      if (!identical(previous, src)) _retiredSources.add(previous);
      _loadProfileInfo();
      unawaited(_startCloudAutoSync());
      unawaited(_maybeUpgradeM3uSource(cfg));
      return;
    }

    if (mounted) setState(() => _loading = true);
    // Safe to close now: the repository below is a different object, so nothing
    // can reach them again.
    for (final retired in _retiredSources) {
      await retired.dispose();
    }
    _retiredSources.clear();
    await _source?.dispose();
    for (final provider in _metadataProviders) {
      provider.close();
    }
    final providers = _buildMetadataProviders(metadata);
    debugPrint(
      '[iptvs.metadata] providers=${providers.map((p) => '${p.provider}:${p.authMode}').join(',')}',
    );
    final src = cfg?.build();
    if (!mounted || gen != _loadActiveGeneration) {
      await src?.dispose();
      for (final provider in providers) {
        provider.close();
      }
      return;
    }
    setState(() {
      _config = cfg;
      _source = src;
      _metadataProviders = providers;
      _metadataConfig = metadata;
      _repo = src == null
          ? null
          : LibraryRepository(
              source: src,
              db: widget.db,
              metadataProviders: providers,
              autoEnrichMetadata: wantsEnrich,
            );
      _loading = false;
    });
    _loadProfileInfo();
    // Re-binds the favorites auto-sync when the profile changed under us —
    // `_loadActive` is what every profile-switch and cloud-screen return calls,
    // and a service left bound to the old profile would push this device's
    // changes into it. A no-op when the profile is unchanged.
    unawaited(_startCloudAutoSync());
    if (cfg != null) unawaited(_maybeUpgradeM3uSource(cfg));
  }

  /// Upgrades an active M3U source that is really an Xtream panel, in the
  /// background.
  ///
  /// The edit screen has offered this since the feature existed, but only on
  /// *save* — so a source added once and never touched again stayed a flat
  /// playlist forever: live channels only, no Movies, no Series, no expiry,
  /// while the same credentials would have answered for all three. That is not
  /// a hypothetical; it is how the M3U source in the field report got there.
  ///
  /// **Deliberately not awaited, and deliberately after the UI is up.** It ends
  /// in a `player_api.php` round trip, and putting that on the boot path would
  /// let a slow or dead panel hold the whole app on a spinner. The cost when it
  /// does nothing is one small background request per app start, and only for a
  /// source whose URL actually carries credentials — [couldBeXtreamPanel] is
  /// what keeps a plain playlist from paying anything at all.
  ///
  /// On success the config is saved and [_loadActive] re-runs against it. That
  /// recursion terminates by construction: the saved config is `xtream`, so the
  /// second pass fails [couldBeXtreamPanel] immediately.
  Future<void> _maybeUpgradeM3uSource(SourceConfig cfg) async {
    if (!couldBeXtreamPanel(cfg)) return;
    // A cloud-managed source's shape belongs to the panel. `pullSources`
    // replaces every managed source wholesale from its cloud row
    // (`store.setAll`), and a pull runs on profile switch as well as on demand
    // — so converting one here would be undone by the next pull and attempted
    // again on the load after it: the source flipping between kinds, a panel
    // probe and a library reload each time, and the upgrade never reaching the
    // cloud anyway, because pushing is a deliberate user action this must not
    // take on their behalf. Saving the source in the edit screen still converts
    // it; that *is* an explicit act, and the user can push it.
    if (await _isCloudManagedSource(cfg.id)) return;
    final gen = _loadActiveGeneration;
    final upgraded = await upgradeM3uToXtream(cfg);
    // The user switched sources (or left) while the panel was answering — that
    // newer load owns the screen now, and saving here would fight it.
    if (upgraded == null || !mounted || gen != _loadActiveGeneration) return;
    await widget.store.save(upgraded);
    if (!mounted || gen != _loadActiveGeneration) return;
    // Same id, so the SQLite cache, favorites and positions all carry over —
    // this reload is a rebuild on the better config, not a re-ingestion.
    await _loadActive();
  }

  /// Whether [id] is a source the cloud panel owns.
  ///
  /// **Fails closed**: anything that stops us answering (no Supabase build, an
  /// unreadable keychain) reports *managed*, so the upgrade is skipped. The
  /// cost of skipping is a source that stays a flat M3U until the user saves
  /// it; the cost of guessing wrong is a source that flips kind on every pull.
  Future<bool> _isCloudManagedSource(String id) async {
    if (!CloudRuntime.hasServer) return false;
    try {
      final managed = await CloudSync(db: widget.db).managedSourceIds();
      return managed.contains(id);
    } catch (_) {
      return true;
    }
  }

  Future<void> _loadProfileInfo() async {
    final gen = _loadActiveGeneration;
    try {
      // Local profile takes precedence (it's the most-recently-selected).
      final localStore = LocalProfileStore();
      final localActiveId = await localStore.activeId();
      if (localActiveId != null) {
        final locals = await localStore.loadAll();
        final local = locals.where((p) => p.id == localActiveId).firstOrNull;
        if (local != null && mounted && gen == _loadActiveGeneration) {
          setState(() {
            _profileName = local.name;
            _profileColorIndex = local.colorIndex;
          });
          return;
        }
      }
      // Fall back to cloud profile.
      if (CloudRuntime.hasServer) {
        final sync = CloudSync(db: widget.db);
        final profiles = await sync.listProfiles();
        final activeId = await sync.activeProfileId();
        if (!mounted || gen != _loadActiveGeneration) return;
        final idx = profiles.indexWhere((p) => p.id == activeId);
        final profile = idx >= 0
            ? profiles[idx]
            : (profiles.isNotEmpty ? profiles.first : null);
        if (profile != null && mounted && gen == _loadActiveGeneration) {
          setState(() {
            _profileName = profile.name;
            _profileColorIndex = profileColorIndexFor(profile.id);
          });
        }
      }
    } catch (_) {
      // Best-effort — avatar falls back to the person icon.
    }
  }

  List<MetadataProvider> _buildMetadataProviders(MetadataConfig metadata) {
    final visual = <MetadataProvider>[];
    if (metadata.preferredVisualProvider == 'tvdb') {
      if (metadata.hasTvdb) {
        visual.add(
          TvdbClient(apiKey: metadata.tvdbApiKey, pin: metadata.tvdbPin),
        );
      }
      if (metadata.hasTmdb) visual.add(TmdbClient(apiKey: metadata.tmdbApiKey));
    } else {
      if (metadata.hasTmdb) visual.add(TmdbClient(apiKey: metadata.tmdbApiKey));
      if (metadata.hasTvdb) {
        visual.add(
          TvdbClient(apiKey: metadata.tvdbApiKey, pin: metadata.tvdbPin),
        );
      }
    }
    return [
      ...visual,
      if (metadata.hasMdblist) MdblistClient(apiKey: metadata.mdblistApiKey),
    ];
  }

  Future<void> _manageSources() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SourcesScreen(store: widget.store, db: widget.db),
      ),
    );
    await _loadActive();
  }

  Future<void> _changeProfile() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProfilePickScreen(
          db: widget.db,
          store: widget.store,
          onDone: () => Navigator.of(context).pop(),
        ),
      ),
    );
    if (!mounted) return;
    // **The catalogue belongs to the profile, not to this screen.** The picker
    // rewrites the store with the chosen profile's sources; reusing the loaded
    // repository (and its source) would keep drawing the previous profile's
    // channels until the app was restarted — reported exactly that way. Dropping
    // them forces `_loadActive` down its rebuild path, which reads the store
    // again and hands the list a fresh repository.
    _forgetLoadedProfile();
    await _loadActive();
  }

  /// Drops the in-memory catalogue so the next load is a real reload.
  ///
  /// Only for a profile hand-over: the sources, the active source and the
  /// metadata providers all belong to the profile that was just left. They are
  /// dropped **and closed here** — `_loadActive`'s own teardown only sees what
  /// is still referenced, so a field cleared without disposing would leave the
  /// old provider client open.
  void _forgetLoadedProfile() {
    final source = _source;
    final providers = _metadataProviders;
    setState(() {
      _repo = null;
      _source = null;
      _config = null;
      _metadataConfig = null;
      _metadataProviders = const [];
      _loading = true;
    });
    if (source != null) unawaited(source.dispose());
    for (final provider in providers) {
      provider.close();
    }
  }

  Future<void> _profileSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CloudSyncScreen(store: widget.store, db: widget.db),
      ),
    );
    await _loadActive();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(store: const AppSettingsStore()),
      ),
    );
  }

  Future<void> _useDemo() async {
    await widget.store.save(
      const SourceConfig(
        id: 'demo',
        kind: SourceKind.demo,
        label: 'Demo',
        fields: {},
      ),
    );
    await widget.store.setActive('demo');
    await _loadActive();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final repo = _repo;
    if (repo == null) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('IPTV Player'),
          actions: [
            IconButton(
              tooltip: 'Help & about',
              icon: const Icon(Icons.help_outline),
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const LegalScreen())),
            ),
          ],
        ),
        // Edge-to-edge (targetSdk 35+): centred content can still reach the
        // system bar on a short landscape viewport.
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'No source configured',
                      style: TextStyle(fontSize: 18),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Bring your own IPTV provider — a Stalker portal, an Xtream '
                      'account, or an M3U playlist. No account is needed to try '
                      'the Demo.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textLo),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      autofocus: true,
                      onPressed: _manageSources,
                      icon: const Icon(Icons.add),
                      label: const Text('Add a source'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _useDemo,
                      child: const Text('Use demo streams'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return ChannelListScreen(
      key: ValueKey(_config!.id), // reset list state when the source changes
      repo: repo,
      config: _config!,
      store: widget.store,
      onManageSources: _manageSources,
      profileName: _profileName,
      profileColorIndex: _profileColorIndex,
      onChangeProfile: _changeProfile,
      // Cloud sync, always wired since option D: an unconfigured build has to
      // be able to reach the "connect a server" form. The screen decides
      // between that form and pairing.
      onProfileSettings: _profileSettings,
      onSettings: _openSettings,
    );
  }
}
