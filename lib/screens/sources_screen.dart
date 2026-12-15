import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart' show KeyRepeatEvent;

import '../data/app_database.dart';
import '../data/diagnostics_log.dart';
import '../data/expiry_cache.dart';
import '../data/metadata_config.dart';
import '../data/net.dart';
import '../data/source_store.dart';
import '../l10n/app_localizations.dart';
import '../sources/source_config.dart';
import '../sources/source.dart';
import '../sources/m3u_upgrade.dart';
import '../theme.dart';
import '../widgets/app_bar_action.dart';
import '../widgets/focusable_card.dart';
import '../widgets/tv_text_field.dart';
import 'cloud_sync_screen.dart';
import 'legal_screen.dart';
import 'profile_pick_screen.dart';
import 'source_settings_screen.dart';

IconData _kindIcon(SourceKind k) {
  switch (k) {
    case SourceKind.stalker:
      return Icons.router_outlined;
    case SourceKind.xtream:
      return Icons.cloud_outlined;
    case SourceKind.m3u:
      return Icons.playlist_play;
    case SourceKind.demo:
      return Icons.play_circle_outline;
  }
}

/// Lists saved providers; lets you add, edit, delete, and pick the active one.
class SourcesScreen extends StatefulWidget {
  final SourceStore store;
  final AppDatabase db;
  const SourcesScreen({super.key, required this.store, required this.db});

  @override
  State<SourcesScreen> createState() => _SourcesScreenState();
}

class _SourcesScreenState extends State<SourcesScreen>
    with WidgetsBindingObserver {
  List<SourceConfig> _sources = const [];
  String? _activeId;
  bool _loading = true;

  /// Whether the first successful load has already placed the D-pad cursor.
  ///
  /// The first card's `autofocus` normally does this, but a focus request
  /// scheduled by the route **underneath** (the channel list's post-playback
  /// `restoreSelection`, or Flutter's own route-pop restoration) can land after
  /// the card does and leave this screen drawn with its focus on the hidden
  /// list: the arrow keys then move a list nobody can see, which reads as
  /// "left/right do nothing" until the app is restarted. Re-claiming the card
  /// after the data is in hand runs after those stale requests.
  bool _didInitialFocus = false;

  // One focus node per source row, so we can land focus back on a specific
  // card after returning from the edit/add route (otherwise Navigator restores
  // focus to the Edit icon the user activated).
  final Map<String, FocusNode> _cardFocus = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final node in _cardFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!mounted) return;
    // A native fullscreen player is a second Activity; on some TV boxes its
    // return leaves this route's focus scope unfocused even though the screen
    // is drawn. Re-claim the cursor only when this route is the visible one -
    // a sheet or editor above it owns focus otherwise.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final id = _activeId != null && _cardFocus.containsKey(_activeId)
        ? _activeId
        : (_sources.isNotEmpty ? _sources.first.id : null);
    _focusCard(id);
  }

  FocusNode _focusNodeFor(String id) =>
      _cardFocus.putIfAbsent(id, () => FocusNode());

  void _focusCard(String? id) {
    if (id == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Only while this route is the one in front: a delayed callback after the
      // user pushed the editor must not pull focus back to the list.
      if (ModalRoute.of(context)?.isCurrent == false) return;
      _cardFocus[id]?.requestFocus();
    });
  }

  Future<void> _reload() async {
    final list = await widget.store.list();
    final active = await widget.store.activeId();
    if (!mounted) return;
    setState(() {
      _sources = list;
      _activeId = active;
      _loading = false;
    });
    if (!_didInitialFocus && list.isNotEmpty) {
      _didInitialFocus = true;
      _focusCard(active ?? list.first.id);
    }
  }

  Future<void> _add() async {
    final before = _sources.map((s) => s.id).toSet();
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => EditSourceScreen(store: widget.store)),
    );
    if (saved != true) return;
    await _reload();
    // Land focus on the newly added source row (fall back to the first card).
    final added = _sources
        .map((s) => s.id)
        .firstWhere((id) => !before.contains(id), orElse: () => '');
    _focusCard(
      added.isNotEmpty
          ? added
          : (_sources.isNotEmpty ? _sources.first.id : null),
    );
  }

  Future<void> _edit(SourceConfig c) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => EditSourceScreen(store: widget.store, existing: c),
      ),
    );
    if (saved != true) return;
    await _reload();
    _focusCard(c.id);
  }

  Future<void> _openSettings(SourceConfig c) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            SourceSettingsScreen(store: widget.store, db: widget.db, config: c),
      ),
    );
    // Settings are saved as they're toggled; refresh so the card reflects them.
    await _reload();
    _focusCard(c.id);
  }

  Future<void> _activate(SourceConfig c) async {
    // Fail closed: never activate a source with missing credentials (e.g. a
    // cloud pull left it locked because this device is E2EE-locked, or the
    // secret was never provisioned). Playback would fail anyway.
    if (sourceCredentialsMissing(c)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).sourcesMissingCredentials),
          duration: const Duration(seconds: 4),
        ),
      );
      return;
    }
    await widget.store.setActive(c.id);
    await _reload();
  }

  /// Move a source one slot up (delta -1) or down (delta +1) and persist the new
  /// order. Keeps the active selection and refocuses the moved row. Note: cloud
  /// sync orders cloud-managed sources from the panel on the next pull, so this
  /// is most useful for the order among local-only sources.
  Future<void> _move(SourceConfig c, int delta) async {
    final i = _sources.indexWhere((s) => s.id == c.id);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= _sources.length) return;
    final list = List<SourceConfig>.of(_sources);
    list.insert(j, list.removeAt(i));
    await widget.store.setAll(list);
    await _reload();
    _focusCard(c.id);
  }

  Future<void> _delete(SourceConfig c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l10n = AppLocalizations.of(ctx);
        return AlertDialog(
          backgroundColor: AppColors.panelHi,
          title: Text(l10n.sourcesDeleteTitle),
          content: Text(l10n.sourcesDeleteBody(c.label)),
          actions: [
            TextButton(
              // Autofocus the *non*-destructive action: on a D-pad an
              // unfocused dialog swallows the first OK press entirely, so the
              // user has to blind-hunt with arrows before anything responds.
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.commonDelete),
            ),
          ],
        );
      },
    );
    if (ok == true) {
      await widget.store.delete(c.id);
      // The cached expiry describes a source that no longer exists. It would
      // age out on its own, but a re-added source can reuse nothing here (ids
      // are freshly minted) so there is no reason to keep it around.
      await const ExpiryCache().forget(c.id);
      // Dropping the config is not dropping the cache: without this the
      // guide and catalogue stay in the database forever, unreachable and
      // dominantly the largest thing in the file (554 MiB for a 688k-row
      // guide). Cloud-managed sources are re-added by the panel; the boot
      // sweep (`pruneOrphanedSources`) covers that path.
      await widget.db.purgeSourceData(c.id);
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.sourcesTitle),
        actions: [
          AppBarAction(
            label: l10n.sourcesProfiles,
            icon: Icons.switch_account_outlined,
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => ProfilePickScreen(
                    db: widget.db,
                    store: widget.store,
                    onDone: () => Navigator.of(ctx).pop(),
                  ),
                ),
              );
              // Switching profiles replaces the source list; refresh.
              await _reload();
            },
          ),
          AppBarAction(
            label: l10n.profileMenuCloudSync,
            icon: Icons.cloud_sync_outlined,
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) =>
                      CloudSyncScreen(store: widget.store, db: widget.db),
                ),
              );
              // A pull may have changed the source list; refresh on return.
              await _reload();
            },
          ),
          AppBarAction(
            label: l10n.sourcesMetadata,
            tooltip: l10n.sourcesMetadataTooltip,
            icon: Icons.auto_awesome_outlined,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    MetadataSettingsScreen(store: widget.store, db: widget.db),
              ),
            ),
          ),
          AppBarAction(
            label: l10n.sourcesPrivacySupport,
            icon: Icons.info_outline,
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const LegalScreen())),
          ),
          const SizedBox(width: 4),
        ],
      ),
      // A FilledButton (rather than a FAB) so it shows the same accent/white
      // focus ring as the "Save source" / "Save" buttons under a D-pad.
      // Autofocus it once loaded with no sources — the first source card
      // already autofocuses (see _buildSourceList), so this is the only
      // D-pad target on a fresh install's first "Sources" visit. Gated on
      // !_loading so it doesn't grab focus during the spinner frame and then
      // block the first card's own autofocus once sources arrive.
      floatingActionButton: FilledButton.icon(
        autofocus: !_loading && _sources.isEmpty,
        onPressed: _add,
        icon: const Icon(Icons.add),
        label: Text(l10n.sourcesAdd),
      ),
      // Edge-to-edge (targetSdk 35+): the Scaffold already keeps the FAB clear of
      // the system bar, but the body underneath it does not inset itself.
      body: SafeArea(
        top: false,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  Expanded(
                    child: _sources.isEmpty
                        ? Center(
                            child: Text(
                              l10n.sourcesEmpty,
                              style: const TextStyle(color: AppColors.textLo),
                            ),
                          )
                        : _buildSourceList(),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildSourceList() {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      scrollCacheExtent: const ScrollCacheExtent.pixels(800),
      itemCount: _sources.length,
      itemBuilder: (context, i) {
        final c = _sources[i];
        return _SourceCard(
          key: ValueKey(c.id),
          config: c,
          active: c.id == _activeId,
          autofocus: i == 0,
          focusNode: _focusNodeFor(c.id),
          canMoveUp: i > 0,
          canMoveDown: i < _sources.length - 1,
          onActivate: () => _activate(c),
          onMoveUp: () => _move(c, -1),
          onMoveDown: () => _move(c, 1),
          onSettings: () => _openSettings(c),
          onEdit: () => _edit(c),
          onDelete: () => _delete(c),
        );
      },
    );
  }
}

class _SourceCard extends StatefulWidget {
  final SourceConfig config;
  final bool active;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool canMoveUp;
  final bool canMoveDown;
  final VoidCallback onActivate;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onSettings;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _SourceCard({
    required this.config,
    required this.active,
    required this.autofocus,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onActivate,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onSettings,
    required this.onEdit,
    required this.onDelete,
    this.focusNode,
    super.key,
  });

  @override
  State<_SourceCard> createState() => _SourceCardState();
}

class _SourceCardState extends State<_SourceCard> {
  // The row's action buttons are skip-traversal so automatic/directional
  // navigation (Up/Down) never lands on them — vertical arrows only ever stop
  // on the row card. Left/Right step through them explicitly, in order:
  // card → up → down → edit → delete (see _handleDirectional).
  final FocusNode _upNode = FocusNode(skipTraversal: true);
  final FocusNode _downNode = FocusNode(skipTraversal: true);
  final FocusNode _settingsNode = FocusNode(skipTraversal: true);
  final FocusNode _editNode = FocusNode(skipTraversal: true);
  final FocusNode _deleteNode = FocusNode(skipTraversal: true);

  final ExpiryCache _expiryCache = const ExpiryCache();

  /// Generation guard for [_fetchExpiry], following the same convention as
  /// `MediaTabController`/`LiveController` (CLAUDE.md, "Async publishes are
  /// generation-guarded").
  ///
  /// `didUpdateWidget` re-fetches whenever the config changes, so an edit can
  /// start a second fetch while the first is still in flight — and the first
  /// now describes credentials that are no longer current. Without this the
  /// slower of the two wins the badge *and* the cache entry, which is the
  /// worst possible pairing: a wrong answer, persisted.
  int _expiryGeneration = 0;

  SubscriptionExpiry _expiry = const SubscriptionExpiry.unknown();
  CatchupCapability _catchup = CatchupCapability.unsupported;
  SourceCapabilities _capabilities = const SourceCapabilities(
    epg: CapabilityAvailability.unknown,
    catchup: CapabilityAvailability.unknown,
    resolution: ResolutionCapability.unknown,
  );
  bool _expiryLoading = true;
  bool _expiryFailed = false;

  @override
  void initState() {
    super.initState();
    _fetchExpiry();
  }

  /// Loads the expiry badge, preferring the device-local cache.
  ///
  /// Every card builds its own `Source` and asks the provider directly, so an
  /// uncached sources screen is one full portal round trip *per card*, on every
  /// visit — and for Stalker that is now a handshake plus `get_profile` plus
  /// `get_main_info`, since the badge has to authorize before the portal will
  /// answer (see `StalkerSource.subscriptionExpiry`). A subscription end date
  /// changes when the user renews and at no other time, so re-asking on every
  /// screen open buys nothing.
  ///
  /// A fresh entry renders with no network at all. A stale one still renders
  /// immediately and is revalidated behind the badge: it is almost certainly
  /// still correct, and showing it beats a spinner on a screen whose whole job
  /// is to tell you about sources at a glance.
  Future<void> _fetchExpiry({bool force = false}) async {
    final generation = ++_expiryGeneration;
    bool current() => mounted && generation == _expiryGeneration;
    final config = widget.config;
    final source = config.build();
    if (mounted) {
      setState(() {
        _catchup = source.catchupCapability;
        _capabilities = capabilitiesOf(source);
      });
    }
    CachedExpiry? cached;
    try {
      cached = await _expiryCache.readAny(config);
    } catch (_) {
      // Cache unavailable (locked keychain, corrupt blob) — just ask.
    }
    if (!current()) {
      await source.dispose();
      return;
    }
    final entry = cached;
    final fresh = canServeCachedExpiry(entry, force: force);
    setState(() {
      if (entry != null) _expiry = entry.expiry;
      // Only spin when there is nothing at all to show.
      _expiryLoading = entry == null;
      _expiryFailed = false;
    });
    if (fresh) {
      // Say that the badge came from the cache, and how old it is.
      //
      // Without this the cache is a silence amplifier, and it hid a real
      // investigation: a source whose lookup had once returned unknown served
      // that answer from cache on every subsequent visit *without calling the
      // provider*, so the source's own "here is why it was unknown" logging
      // never ran either. An exported log then showed a stubbornly unknown
      // badge and — correctly, but uselessly — nothing at all about it.
      // Non-null by `canServeCachedExpiry`, which returns false for a null
      // entry — the analyzer just can't see through the call.
      final served = entry!;
      final ageMinutes = DateTime.now().difference(served.fetchedAt).inMinutes;
      // The hint rides along only on `unknown`, the one kind where the reader
      // wants a different answer and the cache is what is standing in the way.
      // On a dated or unlimited entry it is pure noise on a line that repeats
      // per card per visit.
      final hint = served.expiry.kind == SubscriptionExpiryKind.unknown
          ? ' (save the source to force a re-check)'
          : '';
      DiagnosticsLog.instance.add(
        'library',
        'expiry from cache source=${config.label} '
            'kind=${served.expiry.kind.name} ageMin=$ageMinutes$hint',
      );
      await source.dispose();
      return;
    }
    try {
      final value = await source.subscriptionExpiry();
      // Cached even when this widget is gone — the answer cost a round trip
      // and is just as useful to the next build of this card. Superseded
      // results are the exception: `config` is stale by then, so writing would
      // persist an answer for credentials that have already been replaced.
      if (generation == _expiryGeneration) {
        try {
          await _expiryCache.write(config, value);
        } catch (_) {
          // A cache write failing must never fail the badge.
        }
      }
      if (!current()) return;
      setState(() {
        _expiry = value;
        _expiryLoading = false;
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        // A failed revalidation keeps the value already on screen rather than
        // replacing a good answer with an error.
        _expiryFailed = entry == null;
        _expiryLoading = false;
      });
    } finally {
      await source.dispose();
    }
  }

  @override
  void didUpdateWidget(covariant _SourceCard old) {
    super.didUpdateWidget(old);
    if (old.config.fields.toString() != widget.config.fields.toString() ||
        old.config.settings.toString() != widget.config.settings.toString() ||
        old.config.kind != widget.config.kind) {
      // `force`: this only fires when the user actually changed the source, and
      // that is the moment they expect the badge to re-check. It is also the
      // only control the UI offers for doing so — the cache is otherwise
      // authoritative until it ages out, and an edit that leaves the
      // credentials alone (a label, a catch-up override) keeps the same
      // fingerprint, so without this a cached answer could not be dislodged at
      // all. Save the source to retry a lookup that came back unknown.
      _fetchExpiry(force: true);
    }
  }

  @override
  void dispose() {
    _upNode.dispose();
    _downNode.dispose();
    _settingsNode.dispose();
    _editNode.dispose();
    _deleteNode.dispose();
    super.dispose();
  }

  String _subtitle(AppLocalizations l10n) {
    switch (widget.config.kind) {
      case SourceKind.stalker:
        return 'Stalker · ${redactUrl(widget.config.fields['portal'] ?? '')}';
      case SourceKind.xtream:
        return 'Xtream · ${redactUrl(widget.config.fields['host'] ?? '')}';
      case SourceKind.m3u:
        return 'M3U · ${redactText(widget.config.fields['playlistUrl'] ?? '')}';
      case SourceKind.demo:
        return l10n.sourcesDemoStreams;
    }
  }

  String _capabilitySummary(AppLocalizations l10n) {
    final catchup = switch (_capabilities.catchup) {
      CapabilityAvailability.supported => l10n.sourcesCatchupSupported(
        _catchup.mode.name,
      ),
      CapabilityAvailability.unavailable => l10n.sourcesCatchupUnavailable,
      CapabilityAvailability.unknown => l10n.sourcesCatchupPlaylist,
    };
    final epg = switch (_capabilities.epg) {
      CapabilityAvailability.supported => l10n.sourcesEpgSupported,
      CapabilityAvailability.unavailable => l10n.sourcesEpgUnavailable,
      CapabilityAvailability.unknown => l10n.sourcesEpgPlaylist,
    };
    final resolution = switch (_capabilities.resolution) {
      ResolutionCapability.providerDefined => l10n.sourcesResolutionProvider,
      ResolutionCapability.playlistDefined => l10n.sourcesResolutionPlaylist,
      ResolutionCapability.fixed => l10n.sourcesResolutionFixed,
      ResolutionCapability.unknown => l10n.sourcesResolutionUnknown,
    };
    return '$epg · $catchup · $resolution';
  }

  // Left/Right walk this ordered chain; Up/Down leave the row (buttons are
  // skip-traversal, so vertical movement only finds adjacent row cards).
  List<FocusNode?> get _chain => [
    widget.focusNode,
    _upNode,
    _downNode,
    _settingsNode,
    _editNode,
    _deleteNode,
  ];

  Object? _handleDirectional(DirectionalFocusIntent intent) {
    final focused = FocusManager.instance.primaryFocus;
    final chain = _chain;
    final idx = chain.indexOf(focused);
    switch (intent.direction) {
      case TraversalDirection.right:
        if (idx >= 0 && idx < chain.length - 1) {
          chain[idx + 1]?.requestFocus();
        } else if (idx == -1) {
          // The primary focus is not one of the chain nodes (an inner button
          // node, or focus restored from another route). Falling back to normal
          // traversal beats swallowing the key and leaving Right dead.
          focused?.focusInDirection(intent.direction);
        }
        // On the last button there is nothing further right - consume.
        return null;
      case TraversalDirection.left:
        if (idx > 0) {
          chain[idx - 1]?.requestFocus();
        } else {
          // On the card (or unknown): leave the row leftwards.
          focused?.focusInDirection(intent.direction);
        }
        return null;
      case TraversalDirection.up:
      case TraversalDirection.down:
        focused?.focusInDirection(intent.direction);
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Actions(
      actions: <Type, Action<Intent>>{
        DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
          onInvoke: _handleDirectional,
        ),
      },
      child: FocusableCard(
        autofocus: widget.autofocus,
        focusNode: widget.focusNode,
        onTap: widget.onActivate,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final icon = Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.panelHi,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  _kindIcon(widget.config.kind),
                  color: widget.active ? AppColors.accent : AppColors.textLo,
                ),
              );
              final info = Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.config.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (widget.active) ...[
                          const SizedBox(width: 8),
                          const _ActivePill(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _subtitle(l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textLo,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _capabilitySummary(l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textLo,
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _ExpiryBadge(
                      loading: _expiryLoading,
                      failed: _expiryFailed,
                      expiry: _expiry,
                    ),
                    if (sourceCredentialsMissing(widget.config)) ...[
                      const SizedBox(height: 6),
                      const _NeedsAttentionBadge(),
                    ],
                  ],
                ),
              );
              // Move up/down are always enabled so they stay in the Left/Right
              // focus chain on every row; the parent clamps at the ends and the
              // icon dims when there's nowhere to go.
              final actions = <Widget>[
                IconButton(
                  focusNode: _upNode,
                  icon: Icon(
                    Icons.keyboard_arrow_up,
                    color: widget.canMoveUp ? AppColors.textLo : AppColors.line,
                  ),
                  tooltip: l10n.sourcesMoveUp,
                  onPressed: widget.onMoveUp,
                ),
                IconButton(
                  focusNode: _downNode,
                  icon: Icon(
                    Icons.keyboard_arrow_down,
                    color: widget.canMoveDown
                        ? AppColors.textLo
                        : AppColors.line,
                  ),
                  tooltip: l10n.sourcesMoveDown,
                  onPressed: widget.onMoveDown,
                ),
                IconButton(
                  focusNode: _settingsNode,
                  icon: const Icon(Icons.tune, color: AppColors.textLo),
                  tooltip: l10n.settingsTitle,
                  onPressed: widget.onSettings,
                ),
                IconButton(
                  focusNode: _editNode,
                  icon: const Icon(
                    Icons.edit_outlined,
                    color: AppColors.textLo,
                  ),
                  tooltip: l10n.sourcesEdit,
                  onPressed: widget.onEdit,
                ),
                IconButton(
                  focusNode: _deleteNode,
                  icon: const Icon(
                    Icons.delete_outline,
                    color: AppColors.textLo,
                  ),
                  tooltip: l10n.commonDelete,
                  onPressed: widget.onDelete,
                ),
              ];
              // On phones the four action buttons crush the text if kept on the
              // same row, so drop them onto a second row beneath the content.
              if (constraints.maxWidth < 560) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [icon, const SizedBox(width: 14), info]),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: actions,
                    ),
                  ],
                );
              }
              return Row(
                children: [icon, const SizedBox(width: 14), info, ...actions],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ExpiryBadge extends StatelessWidget {
  final bool loading;
  final bool failed;
  final SubscriptionExpiry expiry;
  const _ExpiryBadge({
    required this.loading,
    required this.failed,
    required this.expiry,
  });

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return Container(
        height: 16,
        width: 90,
        decoration: BoxDecoration(
          color: AppColors.line.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(4),
        ),
      );
    }
    final l10n = AppLocalizations.of(context);
    if (failed) {
      return _chip(
        Icons.error_outline,
        l10n.sourcesExpiryUnavailable,
        AppColors.textLo,
      );
    }
    if (expiry.isUnlimited) {
      return _chip(
        Icons.all_inclusive_rounded,
        l10n.sourcesUnlimited,
        AppColors.textLo,
      );
    }
    final e = expiry.date;
    if (e == null) {
      return _chip(
        Icons.help_outline,
        l10n.sourcesExpiryUnknown,
        AppColors.textLo,
      );
    }
    final expired = e.isBefore(DateTime.now());
    final date =
        '${e.year}-${e.month.toString().padLeft(2, '0')}-${e.day.toString().padLeft(2, '0')}';
    final label = expired
        ? l10n.sourcesExpiredOn(date)
        : l10n.sourcesExpiresOn(date);
    return _chip(
      expired ? Icons.warning_amber_rounded : Icons.event_available,
      label,
      expired ? AppColors.danger : AppColors.textLo,
    );
  }

  Widget _chip(IconData icon, String label, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 13, color: color),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          label,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: color, fontSize: 12),
        ),
      ),
    ],
  );
}

/// A small chip flagging a source whose credentials are missing/locked (e.g. a
/// cloud pull left it locked on an E2EE-locked device). Explains that the source
/// can't be activated until it's unlocked in the panel or edited locally.
class _NeedsAttentionBadge extends StatelessWidget {
  const _NeedsAttentionBadge();

  @override
  Widget build(BuildContext context) {
    const color = AppColors.warning;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.lock_outline, size: 13, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            AppLocalizations.of(context).sourcesNeedsAttention,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: color, fontSize: 12),
          ),
        ),
      ],
    );
  }
}

class _ActivePill extends StatelessWidget {
  const _ActivePill();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        AppLocalizations.of(context).sourcesActive,
        style: const TextStyle(
          color: AppColors.accent,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _FieldSpec {
  final String key;
  final String label;
  final String? hint;
  final bool required;
  final bool obscure;
  const _FieldSpec(
    this.key,
    this.label, {
    this.hint,
    this.required = true,
    this.obscure = false,
  });
}

/// Field keys that carry a URL and get a light format check (parseable +
/// http/https scheme + non-empty host) on top of the plain presence check —
/// so a malformed portal/host/playlist URL is caught here rather than at
/// playback time.
const _urlFieldKeys = {'portal', 'host', 'playlistUrl'};

/// Same visual chrome as `channel_list_chrome.dart`'s `_DropdownFrame`
/// (accent-ring-on-focus, `KeyRepeatEvent` swallowed so D-pad auto-repeat
/// can't misbehave against the popup menu) reimplemented here rather than
/// imported, since `channel_list_chrome.dart` is owned by a concurrent
/// change. A future refactor should extract one shared widget.
class _SourceKindFieldFrame extends StatefulWidget {
  final Widget Function(FocusNode focusNode) builder;

  const _SourceKindFieldFrame({required this.builder});

  @override
  State<_SourceKindFieldFrame> createState() => _SourceKindFieldFrameState();
}

class _SourceKindFieldFrameState extends State<_SourceKindFieldFrame> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(_sync);
  }

  void _sync() {
    if (mounted && _focused != _node.hasFocus) {
      setState(() => _focused = _node.hasFocus);
    }
  }

  @override
  void dispose() {
    _node.removeListener(_sync);
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _focused ? AppColors.panelHi : AppColors.panel,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(
          color: _focused ? AppColors.accent : AppColors.line,
          width: _focused ? 2 : 1,
        ),
      ),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => event is KeyRepeatEvent
            ? KeyEventResult.handled
            : KeyEventResult.ignored,
        child: DropdownButtonHideUnderline(child: widget.builder(_node)),
      ),
    );
  }
}

/// Add or edit a single source.
class EditSourceScreen extends StatefulWidget {
  final SourceStore store;
  final SourceConfig? existing;
  const EditSourceScreen({super.key, required this.store, this.existing});

  @override
  State<EditSourceScreen> createState() => _EditSourceScreenState();
}

class _EditSourceScreenState extends State<EditSourceScreen> {
  late SourceKind _kind;
  late final TextEditingController _label;
  final Map<String, TextEditingController> _fields = {};

  /// Field key → inline error message, cleared as soon as the user edits that
  /// field again. Rendered directly under the offending [TvTextField] rather
  /// than in a bottom SnackBar, so the problem is visible next to the field.
  Map<String, String> _fieldErrors = const {};

  /// True while `_save` is awaiting the M3U→Xtream conversion probe (a live
  /// `player_api.php` request) or the store write, so the button can disable
  /// itself and show a spinner instead of looking frozen — a second tap while
  /// busy would fire a second concurrent probe.
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _kind = widget.existing?.kind ?? SourceKind.stalker;
    _label = TextEditingController(text: widget.existing?.label ?? '');
  }

  @override
  void dispose() {
    _label.dispose();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controller(String key) => _fields.putIfAbsent(
    key,
    () => TextEditingController(text: widget.existing?.fields[key] ?? ''),
  );

  List<_FieldSpec> _specs(SourceKind kind, AppLocalizations l10n) {
    switch (kind) {
      case SourceKind.stalker:
        return [
          _FieldSpec(
            'portal',
            l10n.sourceFieldPortal,
            hint: 'http://host:port/c/',
          ),
          _FieldSpec(
            'mac',
            l10n.sourceFieldMac,
            hint: '00:1A:79:..:..:..',
            obscure: true,
          ),
        ];
      case SourceKind.xtream:
        return [
          _FieldSpec('host', l10n.sourceFieldHost, hint: 'http://host:port'),
          // Username isn't shoulder-surfing-sensitive the way a password is,
          // and masking it makes a typo impossible to spot without a physical
          // keyboard — the exact problem TvTextField's show/hide toggle exists
          // to solve for fields that must stay masked. Leave it visible.
          _FieldSpec('username', l10n.sourceFieldUsername),
          _FieldSpec('password', l10n.sourceFieldPassword, obscure: true),
        ];
      case SourceKind.m3u:
        return [
          _FieldSpec(
            'playlistUrl',
            l10n.sourceFieldPlaylist,
            hint: 'http://.../list.m3u',
          ),
          _FieldSpec('epgUrl', l10n.sourceFieldEpg, required: false),
          _FieldSpec('userAgent', l10n.sourceFieldUserAgent, required: false),
        ];
      case SourceKind.demo:
        return [];
    }
  }

  /// Presence + light URL-format validation, reported per-field (see
  /// [_fieldErrors]) rather than as a single bottom SnackBar for the first
  /// failure. Returns the errors found; empty means the form is valid.
  Map<String, String> _validate(List<_FieldSpec> specs, AppLocalizations l10n) {
    final errors = <String, String>{};
    for (final s in specs) {
      final value = _controller(s.key).text.trim();
      if (s.required && value.isEmpty) {
        errors[s.key] = l10n.sourceFieldRequired(s.label);
        continue;
      }
      if (value.isNotEmpty &&
          _urlFieldKeys.contains(s.key) &&
          !looksLikeValidUrl(value)) {
        errors[s.key] = l10n.sourceFieldInvalidUrl;
      }
    }
    return errors;
  }

  Future<void> _save() async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context);
    final specs = _specs(_kind, l10n);
    final errors = _validate(specs, l10n);
    if (errors.isNotEmpty) {
      setState(() => _fieldErrors = errors);
      return;
    }
    setState(() {
      _fieldErrors = const {};
      _saving = true;
    });
    try {
      // Carry forward any stored field this form does not render, then let
      // the rendered ones win.
      //
      // The form rebuilds `fields` from its own controllers, so a key with no
      // `_FieldSpec` is destroyed by an unrelated edit — change the label,
      // press Save, and it is gone. That is the same bug the `settings`
      // comment below records, arriving through the other map: `epgUrls` (the
      // extra EPG guides, edited in `SourceSettingsScreen`) lives in `fields`
      // rather than `settings` because it is credential-bearing and has to
      // travel as a *secret* to the cloud. Written generally so the next such
      // key is safe by default rather than by remembering this.
      //
      // Kind-guarded for the same reason the settings carry-over is: field
      // keys are provider specific, so carrying them onto a different provider
      // would leave stale locators behind.
      final specKeys = {for (final s in specs) s.key};
      final fields = <String, String>{
        if (widget.existing?.kind == _kind)
          for (final entry in widget.existing!.fields.entries)
            if (!specKeys.contains(entry.key)) entry.key: entry.value,
        for (final s in specs) s.key: _controller(s.key).text.trim(),
      };
      final label = _label.text.trim().isEmpty
          ? _kind.name
          : _label.text.trim();
      var config = SourceConfig(
        id: widget.existing?.id ?? newSourceId(),
        kind: _kind,
        label: label,
        fields: fields,
        // Per-source preferences live on the same config but are managed by
        // `SourceSettingsScreen`, and this form rebuilds the config from its
        // own controllers — so without carrying them, editing a source (even
        // just to fix a typo in its label) silently wiped every hidden
        // category and catch-up override it had.
        //
        // Only when the kind is unchanged: hidden-category ids are provider
        // specific, so carrying them onto a different provider would hide
        // arbitrary categories rather than the ones the user picked.
        settings: widget.existing?.kind == _kind
            ? (widget.existing?.settings ?? const {})
            : const {},
      );
      if (_kind == SourceKind.m3u) {
        final converted = await _maybeConvertM3uToXtream(config);
        if (converted != null) config = converted;
      }
      await widget.store.save(config);
      if (mounted) Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Kept as a thin delegate: the same upgrade now also runs at load time
  /// (`HomeShell`), so the rule for what qualifies and what the converted
  /// config looks like lives in one place rather than being restated here.
  Future<SourceConfig?> _maybeConvertM3uToXtream(SourceConfig m3u) =>
      upgradeM3uToXtream(m3u);

  @override
  Widget build(BuildContext context) {
    // New source: the Type selector picks the field set below it, so it
    // should be the first stop — otherwise a TV user has to go Up from Label,
    // cycle Type, then come back down past Label again. Editing an existing
    // source keeps no autofocus, matching the previous behaviour.
    final isNew = widget.existing == null;
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(isNew ? l10n.sourcesAdd : l10n.sourcesEditTitle),
      ),
      // Edge-to-edge (targetSdk 35+): keep the form — and especially the Save
      // button at its end — clear of the system bar.
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: kSettingsMaxContentWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Label above the field, exactly like every `TvTextField`
                // below it. It used to be an `InputDecoration.labelText`, but
                // that decoration is also `isCollapsed`, which removes the
                // vertical space a floating label needs — so "Type" was drawn
                // *on top of* the kind icon and its value. Matching the
                // surrounding fields fixes the overlap and the inconsistency in
                // one move: this was the only field in the form with a floating
                // label at all.
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 6),
                  child: Text(
                    l10n.sourcesTypeLabel,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                _SourceKindFieldFrame(
                  builder: (focusNode) => DropdownButtonFormField<SourceKind>(
                    focusNode: focusNode,
                    autofocus: isNew,
                    initialValue: _kind,
                    isDense: true,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      // No `labelText`: see the Text above.
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      isCollapsed: true,
                    ),
                    dropdownColor: AppColors.panelHi,
                    borderRadius: BorderRadius.circular(AppRadius.control),
                    items: SourceKind.values
                        .map(
                          (k) => DropdownMenuItem(
                            value: k,
                            child: Row(
                              children: [
                                Icon(
                                  _kindIcon(k),
                                  size: 18,
                                  color: AppColors.textLo,
                                ),
                                const SizedBox(width: 10),
                                Text(k.name.toUpperCase()),
                              ],
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (k) => setState(() => _kind = k ?? _kind),
                  ),
                ),
                const SizedBox(height: 16),
                TvTextField(
                  controller: _label,
                  label: l10n.sourcesLabelOptional,
                  hintText: l10n.sourcesLabelHint,
                  textInputAction: TextInputAction.next,
                ),
                for (final s in _specs(_kind, l10n)) ...[
                  const SizedBox(height: 16),
                  TvTextField(
                    // Keyed by field: switching the kind must not hand one
                    // field's state (its mask, its edit mode) to the next one
                    // sitting at the same position.
                    key: ValueKey('source-field-${s.key}'),
                    controller: _controller(s.key),
                    label: s.label,
                    hintText: s.hint ?? '',
                    obscureText: s.obscure,
                    textInputAction: TextInputAction.next,
                    errorText: _fieldErrors[s.key],
                    onChanged: _fieldErrors.containsKey(s.key)
                        ? (_) => setState(
                            () =>
                                _fieldErrors = {..._fieldErrors}..remove(s.key),
                          )
                        : null,
                  ),
                ],
                const SizedBox(height: 28),
                SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(_saving ? l10n.sourcesSaving : l10n.sourcesSave),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MetadataSettingsScreen extends StatefulWidget {
  final SourceStore store;
  final AppDatabase db;

  const MetadataSettingsScreen({
    super.key,
    required this.store,
    required this.db,
  });

  @override
  State<MetadataSettingsScreen> createState() => _MetadataSettingsScreenState();
}

class _MetadataSettingsScreenState extends State<MetadataSettingsScreen> {
  final _tmdb = TextEditingController();
  final _tvdb = TextEditingController();
  final _tvdbPin = TextEditingController();
  final _mdblist = TextEditingController();
  String _provider = 'tmdb';
  bool _autoEnrich = true;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tmdb.dispose();
    _tvdb.dispose();
    _tvdbPin.dispose();
    _mdblist.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final config = await widget.store.metadataConfig();
    if (!mounted) return;
    setState(() {
      _provider = config.preferredVisualProvider;
      _tmdb.text = config.tmdbApiKey;
      _tvdb.text = config.tvdbApiKey;
      _tvdbPin.text = config.tvdbPin;
      _mdblist.text = config.mdblistApiKey;
      _autoEnrich = config.autoEnrich;
      _loading = false;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await widget.store.saveMetadataConfig(
      MetadataConfig(
        provider: _provider,
        tmdbApiKey: MetadataConfig.normalizeTmdbCredential(_tmdb.text),
        tvdbApiKey: _tvdb.text.trim(),
        tvdbPin: _tvdbPin.text.trim(),
        mdblistApiKey: _mdblist.text.trim(),
        autoEnrich: _autoEnrich,
      ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).metadataSavedSnack)),
    );
  }

  Future<void> _clearMetadataCache() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l10n = AppLocalizations.of(ctx);
        return AlertDialog(
          backgroundColor: AppColors.panelHi,
          title: Text(l10n.metadataClearTitle),
          content: Text(l10n.metadataClearBody),
          actions: [
            TextButton(
              // Autofocus the *non*-destructive action: on a D-pad an
              // unfocused dialog swallows the first OK press entirely, so the
              // user has to blind-hunt with arrows before anything responds.
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.metadataClearConfirm),
            ),
          ],
        );
      },
    );
    if (ok != true) return;
    await widget.db.clearExternalMetadata();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).metadataClearedSnack)),
    );
  }

  Future<void> _resetMetadataAndDisplay() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l10n = AppLocalizations.of(ctx);
        return AlertDialog(
          backgroundColor: AppColors.panelHi,
          title: Text(l10n.metadataResetTitle),
          content: Text(l10n.metadataResetBody),
          actions: [
            TextButton(
              // Autofocus the *non*-destructive action: on a D-pad an
              // unfocused dialog swallows the first OK press entirely, so the
              // user has to blind-hunt with arrows before anything responds.
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.metadataResetConfirm),
            ),
          ],
        );
      },
    );
    if (ok != true) return;
    await widget.db.clearExternalMetadata();
    await widget.db.resetEnrichedMediaDisplayFields();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).metadataResetSnack)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.metadataTitle)),
      // Edge-to-edge (targetSdk 35+): keep the form clear of the system bar.
      body: SafeArea(
        top: false,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: kSettingsMaxContentWidth,
                  ),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(
                        l10n.metadataProviderTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.metadataProviderBody,
                        style: const TextStyle(color: AppColors.textLo),
                      ),
                      const SizedBox(height: 16),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'tmdb', label: Text('TMDB')),
                          ButtonSegment(value: 'tvdb', label: Text('TVDB')),
                        ],
                        selected: {_provider},
                        onSelectionChanged: (value) =>
                            setState(() => _provider = value.first),
                      ),
                      const SizedBox(height: 16),
                      TvTextField(
                        controller: _tmdb,
                        label: l10n.metadataTmdbLabel,
                        hintText: l10n.metadataTmdbHint,
                        obscureText: true,
                        autofocus: true,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 12),
                      TvTextField(
                        controller: _tvdb,
                        label: l10n.metadataTvdbLabel,
                        hintText: l10n.metadataTvdbHint,
                        obscureText: true,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 12),
                      TvTextField(
                        controller: _tvdbPin,
                        label: l10n.metadataTvdbPinLabel,
                        hintText: l10n.metadataTvdbPinHint,
                        obscureText: true,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 12),
                      TvTextField(
                        controller: _mdblist,
                        label: l10n.metadataMdbListLabel,
                        hintText: l10n.metadataMdbListHint,
                        obscureText: true,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _save(),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.metadataChangesApply,
                        style: const TextStyle(
                          color: AppColors.textLo,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 16),
                      SwitchListTile(
                        value: _autoEnrich,
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.metadataAutoEnrichTitle),
                        subtitle: Text(
                          l10n.metadataAutoEnrichSubtitle,
                          style: const TextStyle(color: AppColors.textLo),
                        ),
                        onChanged: (value) =>
                            setState(() => _autoEnrich = value),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _clearMetadataCache,
                        icon: const Icon(Icons.delete_sweep_outlined),
                        label: Text(l10n.metadataClearCache),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _resetMetadataAndDisplay,
                        icon: const Icon(Icons.restore_outlined),
                        label: Text(l10n.metadataResetDisplay),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        height: 48,
                        child: FilledButton.icon(
                          onPressed: _saving ? null : _save,
                          icon: _saving
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.save_outlined),
                          label: Text(_saving ? l10n.sourcesSaving : l10n.metadataSave),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
