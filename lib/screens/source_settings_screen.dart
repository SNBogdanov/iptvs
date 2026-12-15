import 'package:flutter/material.dart';

import '../data/app_database.dart';
import '../data/category_visibility.dart';
import '../data/net.dart' show looksLikeValidUrl;
import '../player/buffer_preset.dart';
import '../player/channel_dwell.dart';
import '../data/source_store.dart';
import '../l10n/app_localizations.dart';
import '../sources/epg_guides.dart' show kMaxEpgGuides;
import '../sources/m3u_upgrade.dart';
import '../sources/refresh_interval.dart';
import '../sources/source.dart';
import '../sources/source_config.dart';
import '../sources/xtream_source.dart' show validatedXtreamStreamExtension;
import '../theme.dart';
import '../widgets/focusable_card.dart';
import '../widgets/tv_text_field.dart';

/// A category as this screen renders it, regardless of which kind it came
/// from — the three provider lists have different element types but identical
/// needs here.
typedef CategoryEntry = ({String id, String title});

/// The next hidden-category set when bulk-toggling [affected]: [hide] true adds
/// them all (union), false reveals them (difference). Pure so the bulk Show
/// all / Hide all controls — which operate on the *filtered* subset and must
/// leave off-screen categories untouched — stay unit-testable.
Set<String> bulkToggleHidden(
  Set<String> current,
  Iterable<String> affected, {
  required bool hide,
}) {
  final next = current.toSet();
  if (hide) {
    next.addAll(affected);
  } else {
    next.removeAll(affected);
  }
  return next;
}

/// The next value in the [_StreamFormatTile] cycle: unset (automatic — the
/// panel's own `container_extension`, else the platform default) → `ts` →
/// `m3u8` → unset. Pure so the tri-state cycle stays unit-testable; [current]
/// outside `{null, 'ts', 'm3u8'}` (including a value this screen never wrote)
/// is treated as unset, matching
/// [validatedXtreamStreamExtension]'s own fallback.
String? nextStreamExtension(String? current) {
  const order = <String?>[null, 'ts', 'm3u8'];
  final idx = order.indexOf(current);
  return order[((idx < 0 ? 0 : idx) + 1) % order.length];
}

/// Per-source preferences. The first capability is enabling/disabling
/// categories: a disabled category (and everything in it) is hidden from
/// browsing for this source. Reads the source's cached category lists so it
/// works without rebuilding a live [Source]; persists toggles onto
/// [SourceConfig.settings] via the [SourceStore].
class SourceSettingsScreen extends StatefulWidget {
  final SourceStore store;
  final AppDatabase db;
  final SourceConfig config;

  const SourceSettingsScreen({
    super.key,
    required this.store,
    required this.db,
    required this.config,
  });

  @override
  State<SourceSettingsScreen> createState() => _SourceSettingsScreenState();
}

class _SourceSettingsScreenState extends State<SourceSettingsScreen> {
  late SourceConfig _config = widget.config;

  /// Every category, per kind, as a uniform (id, title) list.
  ///
  /// Materialised once per [_load] rather than derived per call. It used to be
  /// three typed lists mapped and copied inside [_all] on every invocation,
  /// and [_filtered], [_hasAnyMatch] and each section header all called that —
  /// so a provider's whole category list was copied roughly eight times per
  /// build, and a build happens on every keystroke and every toggle.
  Map<ContentKind, List<CategoryEntry>> _allByKind = const {};
  bool _loading = true;

  final TextEditingController _searchController = TextEditingController();
  late final TextEditingController _catchupTimezoneController =
      TextEditingController(
        text: _config.settings['catchupTimezone']?.toString() ?? '',
      );
  late final TextEditingController _catchupOffsetController =
      TextEditingController(
        text: _config.settings['catchupOffsetMinutes']?.toString() ?? '',
      );
  late final TextEditingController _catchupDaysController =
      TextEditingController(
        text: _config.settings['catchupMaxDays']?.toString() ?? '',
      );
  String _query = '';
  String? _catchupError;
  String? _epgError;
  bool _upgrading = false;

  /// One controller per extra guide URL, in priority order.
  ///
  /// Seeded from the stored field and thereafter the source of truth for the
  /// editor — rows are added and removed here, and only [_saveEpgGuides] writes
  /// back. Kept as a growable list of controllers rather than a list of strings
  /// so a row keeps its cursor and composing state while its neighbours change.
  late final List<TextEditingController> _epgControllers = [
    for (final url in _config.extraEpgUrls) TextEditingController(text: url),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _catchupTimezoneController.dispose();
    _catchupOffsetController.dispose();
    _catchupDaysController.dispose();
    for (final c in _epgControllers) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    // The cache is keyed by the stable SourceConfig UUID exposed as Source.id.
    // Resolve it through the built source so this screen stays provider-neutral.
    final source = _config.build();
    final sourceId = source.id;
    await source.dispose();
    final live = await widget.db.readCategories(sourceId);
    final movies = await widget.db.readMediaCategories(
      sourceId,
      ContentKind.movie,
    );
    final series = await widget.db.readMediaCategories(
      sourceId,
      ContentKind.series,
    );
    if (!mounted) return;
    setState(() {
      _allByKind = {
        ContentKind.live: [for (final c in live) (id: c.id, title: c.title)],
        ContentKind.movie: [for (final c in movies) (id: c.id, title: c.title)],
        ContentKind.series: [
          for (final c in series) (id: c.id, title: c.title),
        ],
      };
      // The filtered lists are derived from what just changed.
      _filteredCacheQuery = null;
      _loading = false;
    });
    await _migrateCategoryAllowlists();
  }

  /// Gives an existing hidden-category configuration an allowlist.
  ///
  /// Before the allowlist existed, a new provider category was simply absent
  /// from the hidden set and therefore visible. On the first load after this
  /// change, the categories visible **now** are recorded as the allowlist;
  /// every category added later is outside it and stays hidden. The category
  /// that prompted the change may already have been synced by then - hiding it
  /// once puts it in the hidden set.
  Future<void> _migrateCategoryAllowlists() async {
    var next = _config;
    for (final kind in ContentKind.values) {
      final hidden = next.hiddenCategoryIds(kind);
      if (hidden.isEmpty || next.visibleCategoryIds(kind) != null) continue;
      final ids = _all(kind).map((c) => c.id);
      if (ids.isEmpty) continue;
      next = next.withCategoryVisibility(
        kind,
        hidden: hidden,
        visible: categoryAllowlistFor(hidden: hidden, currentIds: ids),
      );
    }
    if (identical(next, _config)) return;
    setState(() => _config = next);
    await widget.store.save(next);
  }

  /// All categories for [kind] as a uniform (id, title) list.
  List<CategoryEntry> _all(ContentKind kind) => _allByKind[kind] ?? const [];

  /// The query the cached filter results below were computed for, or null when
  /// they must be recomputed ([_load] replaced the categories).
  String? _filteredCacheQuery;
  Map<ContentKind, List<CategoryEntry>> _filteredCache = const {};

  /// [kind]'s categories matching the current search query.
  ///
  /// Cached on the query, so a *toggle* — which rebuilds but changes no
  /// filtering input — doesn't re-scan every category title of every kind.
  List<CategoryEntry> _filtered(ContentKind kind) {
    final q = _query.trim().toLowerCase();
    if (_filteredCacheQuery != q) {
      _filteredCacheQuery = q;
      _filteredCache = {
        for (final k in const [
          ContentKind.live,
          ContentKind.movie,
          ContentKind.series,
        ])
          k: q.isEmpty
              ? _all(k)
              : _all(
                  k,
                ).where((c) => c.title.toLowerCase().contains(q)).toList(),
      };
    }
    return _filteredCache[kind] ?? const [];
  }

  Future<void> _save(SourceConfig next) async {
    setState(() => _config = next);
    await widget.store.save(next);
  }

  Future<void> _toggle(ContentKind kind, String categoryId) async {
    final hidden = _effectiveHidden(kind).toSet();
    if (!hidden.add(categoryId)) hidden.remove(categoryId);
    await _saveCategoryVisibility(kind, hidden);
  }

  /// The ids hidden for [kind], including a provider category that appeared
  /// after the user configured hiding.
  ///
  /// The explicit hidden set cannot name an id it has never seen, so once an
  /// allowlist exists every current id outside it reads as hidden. That is what
  /// keeps a new provider category hidden instead of quietly showing up next
  /// to the categories the user chose to keep.
  Set<String> _effectiveHidden(ContentKind kind) => effectiveHiddenCategoryIds(
    hidden: _config.hiddenCategoryIds(kind),
    visible: _config.visibleCategoryIds(kind),
    currentIds: _all(kind).map((c) => c.id),
  );

  /// Persists [hidden] together with the resulting allowlist.
  ///
  /// The allowlist is "what is visible among the categories we know now", so a
  /// category the provider adds later is absent from it and stays hidden. An
  /// empty hidden set clears the allowlist: with nothing hidden, new
  /// categories are visible again.
  Future<void> _saveCategoryVisibility(
    ContentKind kind,
    Set<String> hidden,
  ) async {
    final visible = categoryAllowlistFor(
      hidden: hidden,
      currentIds: _all(kind).map((c) => c.id),
    );
    await _save(
      _config.withCategoryVisibility(
        kind,
        hidden: hidden,
        visible: hidden.isEmpty ? null : visible,
      ),
    );
  }

  /// Shows or hides one **section** (Live / Movies / Series) for this source.
  ///
  /// The last visible section cannot be turned off: the list would have nothing
  /// to draw and the tab row (the only way back) would be gone with it. Refusing
  /// here keeps the switch honest — the user sees "On" and a message.
  Future<void> _toggleSection(ContentKind kind) async {
    final hidden = _config.hiddenSections.toSet();
    if (hidden.contains(kind)) {
      hidden.remove(kind);
    } else {
      if (_config.visibleSections.length <= 1) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).sourceSettingsAtLeastOneSection,
            ),
          ),
        );
        return;
      }
      hidden.add(kind);
    }
    await _save(_config.withHiddenSections(hidden));
  }

  /// Show/Hide every currently-visible (filtered) category of [kind]. Off-screen
  /// categories keep their state (the helper merges rather than replaces).
  Future<void> _bulkSection(ContentKind kind, {required bool hide}) async {
    final ids = _filtered(kind).map((c) => c.id);
    final next = bulkToggleHidden(_effectiveHidden(kind), ids, hide: hide);
    await _saveCategoryVisibility(kind, next);
  }

  /// Show/Hide the filtered categories across all three kinds in one save.
  Future<void> _bulkAll({required bool hide}) async {
    var next = _config;
    for (final kind in ContentKind.values) {
      final ids = _filtered(kind).map((c) => c.id);
      final hidden = bulkToggleHidden(
        effectiveHiddenCategoryIds(
          hidden: next.hiddenCategoryIds(kind),
          visible: next.visibleCategoryIds(kind),
          currentIds: _all(kind).map((c) => c.id),
        ),
        ids,
        hide: hide,
      );
      final visible = categoryAllowlistFor(
        hidden: hidden,
        currentIds: _all(kind).map((c) => c.id),
      );
      next = next.withCategoryVisibility(
        kind,
        hidden: hidden,
        visible: hidden.isEmpty ? null : visible,
      );
    }
    await _save(next);
  }

  /// The guide this source already has without any user configuration, named
  /// for the read-only first row of the editor. Null when there is none, which
  /// is an M3U playlist carrying neither an explicit EPG URL nor a `url-tvg`
  /// header — there, a user-added guide is the *only* guide.
  String? _builtInGuideLabel(AppLocalizations l10n) => switch (_config.kind) {
    SourceKind.xtream => l10n.builtInGuideXtream,
    SourceKind.stalker => l10n.builtInGuideStalker,
    SourceKind.m3u =>
      (_config.fields['epgUrl'] ?? '').isNotEmpty
          ? l10n.builtInGuideM3uUrl
          : l10n.builtInGuideM3uTvg,
    SourceKind.demo => null,
  };

  void _addEpgGuide() {
    setState(() => _epgControllers.add(TextEditingController()));
  }

  Future<void> _cycleBufferPreset() async {
    final next = nextBufferPreset(
      bufferPresetFromName(_config.bufferPresetName),
    );
    final settings = <String, dynamic>{..._config.settings};
    if (next == BufferPreset.normal) {
      // Normal is the default, so store nothing — a source that never moved
      // off it serializes exactly as it did before this setting existed.
      settings.remove('bufferPreset');
    } else {
      settings['bufferPreset'] = next.storageName;
    }
    await _save(_config.copyWith(settings: settings));
  }

  /// Advances the auto-switch dwell to the next step on its ladder.
  ///
  /// Only a **non-default** value is ever written, and the default is removed
  /// rather than stored — the same trick `autoResumeLastChannel` uses, so a
  /// source nobody touched keeps serializing byte-for-byte as it did before
  /// this setting existed and it costs no cloud churn and no migration.
  Future<void> _cycleChannelDwell() async {
    final current = channelDwellFromSeconds(_config.channelDwellSeconds);
    final next = nextChannelDwell(current);
    final settings = <String, dynamic>{..._config.settings};
    if (next == kDefaultChannelDwell) {
      settings.remove('channelDwellSeconds');
    } else {
      settings['channelDwellSeconds'] = next.storageValue;
    }
    await _save(_config.copyWith(settings: settings));
  }

  /// Advances the catalogue refresh interval to the next rung.
  ///
  /// Only a **non-default** value is ever written, and the default is removed
  /// rather than stored — the same no-cloud-churn trick `_cycleChannelDwell`
  /// uses, so a source nobody touched serializes byte-for-byte as it did before
  /// this setting existed.
  Future<void> _cycleRefreshInterval() async {
    final values = SourceRefreshInterval.values;
    final current = _config.refreshInterval;
    final next = values[(values.indexOf(current) + 1) % values.length];
    final settings = <String, dynamic>{..._config.settings};
    if (next == SourceRefreshInterval.defaultInterval) {
      settings.remove('refreshInterval');
    } else {
      settings['refreshInterval'] = next.storageValue;
    }
    await _save(_config.copyWith(settings: settings));
  }

  /// Turns the start-up resume off, or back on.
  ///
  /// Storing only `false` is what makes "on" free: a source nobody touched
  /// keeps serializing exactly as it did before the setting existed, so it adds
  /// no cloud churn and needs no migration. A `SwitchListTile` would be the
  /// obvious widget, and wrong here — this screen is D-pad driven, so the
  /// control is a focusable card that toggles on activation like the buffer
  /// tile beside it.
  Future<void> _toggleResumeOnLaunch() async {
    final settings = <String, dynamic>{..._config.settings};
    if (_config.autoResumeLastChannel) {
      settings['autoResumeLastChannel'] = false;
    } else {
      settings.remove('autoResumeLastChannel');
    }
    await _save(_config.copyWith(settings: settings));
  }

  /// Turns metadata enrichment off, or back on.
  ///
  /// The same "only `false` is ever written" shape as the resume toggle: a
  /// source nobody touched keeps serializing exactly as it did before the
  /// setting existed. `enrichMetadata` is a constructor argument on the
  /// repository, so the toggle takes effect when the source is next loaded —
  /// the same "applies on next load" contract the EPG guides have.
  Future<void> _toggleEnrichMetadata() async {
    final settings = <String, dynamic>{..._config.settings};
    if (_config.enrichMetadata) {
      settings['enrichMetadata'] = false;
    } else {
      settings.remove('enrichMetadata');
    }
    await _save(_config.copyWith(settings: settings));
  }

  Future<void> _saveEpgGuides() async {
    final l10n = AppLocalizations.of(context);
    final urls = <String>[];
    for (final controller in _epgControllers) {
      final url = controller.text.trim();
      if (url.isEmpty) continue; // a blank row is "not filled in yet"
      if (!looksLikeValidUrl(url, requireScheme: true)) {
        setState(() => _epgError = l10n.sourceFieldInvalidUrl);
        return;
      }
      // A duplicate would be silently dropped by the merge anyway (the second
      // copy finds every channel already claimed), so say so rather than
      // letting the user think it did something.
      if (urls.contains(url)) {
        setState(() => _epgError = l10n.epgErrDuplicate);
        return;
      }
      urls.add(url);
    }
    final fields = <String, String>{..._config.fields};
    if (urls.isEmpty) {
      fields.remove('epgUrls');
    } else {
      fields['epgUrls'] = urls.join('\n');
    }
    await _save(_config.copyWith(fields: fields));
    // Without this the new guide is invisible for up to `_epgMaxAge` — the
    // refresh is skipped while the cached guide is still young, which is right
    // for a periodic refresh and wrong when the set of guides just changed.
    await widget.db.invalidateEpg(_config.id);
    if (!mounted) return;
    // Empty rows are deliberately **left in place**. Pruning them here looked
    // tidier, but `_saveEpgGuides` also runs from a row's own Done key — so
    // pressing Done in Guide 2 deleted the blank Guide 3 the user had just
    // added and was about to fill in, with no explanation. An empty row costs
    // nothing: it is skipped on save, and it is where the user was typing.
    setState(() => _epgError = null);
    ScaffoldMessenger.of(context).showSnackBar(
      // Honest about the timing: the running `Source` still holds the old URL
      // list, so the guides take effect when the source is next built — the
      // same "applies on next load" contract the catch-up overrides above have.
      SnackBar(content: Text(l10n.sourceSettingsEpgSaved)),
    );
  }

  Future<void> _saveCatchupOverrides() async {
    final l10n = AppLocalizations.of(context);
    final timezone = _catchupTimezoneController.text.trim();
    final offsetText = _catchupOffsetController.text.trim();
    final daysText = _catchupDaysController.text.trim();
    final offset = offsetText.isEmpty ? null : int.tryParse(offsetText);
    final days = daysText.isEmpty ? null : int.tryParse(daysText);
    String? error;
    if (!isSupportedCatchupTimezone(timezone)) {
      error = l10n.catchupErrTimezone;
    } else if (offsetText.isNotEmpty &&
        (offset == null || offset < -14 * 60 || offset > 14 * 60)) {
      error = l10n.catchupErrOffset;
    } else if (daysText.isNotEmpty &&
        (days == null || days <= 0 || days > 365)) {
      error = l10n.catchupErrDays;
    }
    if (error != null) {
      setState(() => _catchupError = error);
      return;
    }
    final settings = <String, dynamic>{..._config.settings}
      ..remove('catchupTimezone')
      ..remove('catchupOffsetMinutes')
      ..remove('catchupMaxDays');
    if (timezone.isNotEmpty) settings['catchupTimezone'] = timezone;
    if (offset != null) settings['catchupOffsetMinutes'] = offset;
    if (days != null) settings['catchupMaxDays'] = days;
    await _save(_config.copyWith(settings: settings));
    if (!mounted) return;
    setState(() => _catchupError = null);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.sourceSettingsCatchupSaved)),
    );
  }

  /// The explicit override, or `null` for "unset" (the automatic case — the
  /// panel's own `container_extension`, else the platform default). Delegates
  /// to [validatedXtreamStreamExtension] rather than re-checking membership
  /// here, because the tile's label and `XtreamSource`'s resolution have to
  /// agree on which stored values count as a choice — they disagreed on case
  /// and surrounding whitespace before, so a hand-edited `'TS'` read as unset
  /// here and as a choice there.
  String? get _streamExtension => validatedXtreamStreamExtension(
    _config.settings['streamExtension']?.toString(),
  );

  /// Cycles Automatic → .ts → .m3u8 → Automatic. Only ever called from a user
  /// tap, so opening this screen never writes a value that pins a source away
  /// from tracking the platform default.
  Future<void> _cycleStreamExtension() async {
    final next = nextStreamExtension(_streamExtension);
    final settings = <String, dynamic>{..._config.settings};
    if (next == null) {
      settings.remove('streamExtension');
    } else {
      settings['streamExtension'] = next;
    }
    await _save(_config.copyWith(settings: settings));
  }

  /// Whether live playback uses the panel's own `direct_source` / `stream_url`
  /// verbatim. Only ever `true` is written — an explicit choice is needed to
  /// turn this on, since the fallback (a composed URL) is the one that survives
  /// an expiring direct link, so a stray value must never read as consent.
  bool get _useDirectUrl => _config.settings['useDirectUrl'] == true;

  Future<void> _toggleDirectUrl() async {
    final settings = <String, dynamic>{..._config.settings};
    final next = !_useDirectUrl;
    if (next) {
      settings['useDirectUrl'] = true;
    } else {
      // Removed rather than written `false`, so the key stays absent on every
      // install that never turned it on — the same shape the format tile uses.
      settings.remove('useDirectUrl');
    }
    await _save(_config.copyWith(settings: settings));
  }

  /// Converts this M3U source into a real Xtream one, after the panel proves
  /// it is one.
  ///
  /// The probe is the whole point: the panel URL *shape* is only a guess (some
  /// resellers serve `get.php` and no `player_api.php` at all), and this
  /// rewrites a saved source — so it converts on a real authentication or not
  /// at all. That verification is also why the offer lives here rather than in
  /// the web panel, which can't reach a provider from a browser.
  Future<void> _upgradeToXtream() async {
    if (_upgrading) return;
    setState(() => _upgrading = true);
    SourceConfig? upgraded;
    try {
      upgraded = await upgradeM3uToXtream(_config);
    } finally {
      if (mounted) setState(() => _upgrading = false);
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = AppLocalizations.of(context);
    if (upgraded == null) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.sourceSettingsUpgradeFailed)),
      );
      return;
    }
    await _save(upgraded);
    // Categories were read for the M3U source; the id is unchanged, but the
    // kind now exposes movie/series categories the previous load never asked
    // for.
    await _load();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.sourceSettingsUpgradeDone),
        duration: const Duration(seconds: 5),
      ),
    );
  }

  bool get _hasAnyMatch =>
      ContentKind.values.any((k) => _filtered(k).isNotEmpty);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.sourceSettingsTitle(_config.label))),
      // Edge-to-edge (targetSdk 35+): keep the category list clear of the system
      // bar (it sits on the side in landscape).
      body: SafeArea(
        top: false,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: kSettingsMaxContentWidth,
                  ),
                  // Slivers, not `ListView(children: [...])`. That form is
                  // **not lazy**: it builds every child up front, so a provider
                  // with thousands of categories built thousands of
                  // `FocusableCard`s on the first frame — and again on every
                  // keystroke and every toggle, since each one rebuilds this
                  // screen. That is the "press scroll and it moves the day
                  // after tomorrow" report. The category rows are the only
                  // unbounded part of this screen, so they are the part that
                  // has to be built on demand; everything above them is a fixed
                  // handful of widgets and stays eager.
                  child: CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        sliver: SliverList.list(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 8, 6, 12),
                              child: Text(
                                l10n.sourceSettingsCategoriesHint,
                                style: const TextStyle(color: AppColors.textLo),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(2, 0, 2, 4),
                              child: TvTextField(
                                controller: _searchController,
                                hintText: l10n.sourceSettingsSearchCategories,
                                autofocus: true,
                                textInputAction: TextInputAction.search,
                                prefixIcon: const Icon(Icons.search, size: 20),
                                // The built-in clear button is a real D-pad stop (a
                                // suffixIcon sits behind the edit barrier) — TvTextField.
                                showClear: _query.isNotEmpty,
                                onClear: () {
                                  _searchController.clear();
                                  setState(() => _query = '');
                                },
                                onChanged: (v) => setState(() => _query = v),
                              ),
                            ),
                            if (_hasAnyMatch)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(2, 8, 2, 0),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: _BulkButton(
                                        label: l10n.sourceSettingsShowAll,
                                        icon: Icons.visibility,
                                        onTap: () => _bulkAll(hide: false),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: _BulkButton(
                                        label: l10n.sourceSettingsHideAll,
                                        icon: Icons.visibility_off_outlined,
                                        onTap: () => _bulkAll(hide: true),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsSectionsHeading,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                              child: Text(
                                l10n.sourceSettingsSectionsHint,
                                style: const TextStyle(
                                  color: AppColors.textLo,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            _SectionToggleTile(
                              kind: ContentKind.live,
                              visible: _config.visibleSections.contains(
                                ContentKind.live,
                              ),
                              onTap: () => _toggleSection(ContentKind.live),
                            ),
                            for (final kind in _config.providedSections)
                              if (kind != ContentKind.live) ...[
                                const SizedBox(height: 8),
                                _SectionToggleTile(
                                  kind: kind,
                                  visible: _config.visibleSections.contains(
                                    kind,
                                  ),
                                  onTap: () => _toggleSection(kind),
                                ),
                              ],
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsAdvancedCatchup,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                              child: Text(
                                l10n.sourceSettingsAdvancedCatchupHint,
                                style: const TextStyle(
                                  color: AppColors.textLo,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            TvTextField(
                              controller: _catchupTimezoneController,
                              hintText: l10n.sourceSettingsTimezoneHint,
                              label: l10n.sourceSettingsTimezoneLabel,
                              textInputAction: TextInputAction.next,
                            ),
                            const SizedBox(height: 8),
                            TvTextField(
                              controller: _catchupOffsetController,
                              hintText: l10n.sourceSettingsOffsetHint,
                              label: l10n.sourceSettingsOffsetLabel,
                              textInputAction: TextInputAction.next,
                            ),
                            const SizedBox(height: 8),
                            TvTextField(
                              controller: _catchupDaysController,
                              hintText: l10n.sourceSettingsDaysHint,
                              label: l10n.sourceSettingsDaysLabel,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _saveCatchupOverrides(),
                            ),
                            if (_catchupError != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
                                child: Text(
                                  _catchupError!,
                                  style: const TextStyle(
                                    color: AppColors.danger,
                                  ),
                                ),
                              ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: FilledButton.icon(
                                  onPressed: _saveCatchupOverrides,
                                  icon: const Icon(Icons.save_outlined),
                                  label: Text(l10n.sourceSettingsSaveCatchup),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsBufferTitle,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            _BufferPresetTile(
                              preset: bufferPresetFromName(
                                _config.bufferPresetName,
                              ),
                              onTap: _cycleBufferPreset,
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsOnStartHeading,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            _ResumeOnLaunchTile(
                              enabled: _config.autoResumeLastChannel,
                              onTap: _toggleResumeOnLaunch,
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsRefreshTitle,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            _RefreshIntervalTile(
                              interval: _config.refreshInterval,
                              onTap: _cycleRefreshInterval,
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsChannelSwitchingHeading,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            _ChannelDwellTile(
                              dwell: channelDwellFromSeconds(
                                _config.channelDwellSeconds,
                              ),
                              onTap: _cycleChannelDwell,
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsMetadataHeading,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            _EnrichMetadataTile(
                              enabled: _config.enrichMetadata,
                              onTap: _toggleEnrichMetadata,
                            ),
                            // Extra XMLTV guides. Here rather than on the
                            // add/edit source form because it is an ongoing
                            // per-source adjustment rather than part of setting
                            // one up — and because Xtream and Stalker have no
                            // EPG field on that form at all, while both can use
                            // a top-up guide.
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                              child: Text(
                                l10n.sourceSettingsEpgGuidesHeading,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                              child: Text(
                                l10n.sourceSettingsEpgGuidesHint,
                                style: const TextStyle(
                                  color: AppColors.textLo,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            if (_builtInGuideLabel(l10n) != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                                child: Row(
                                  children: [
                                    const Text(
                                      '1. ',
                                      style: TextStyle(
                                        color: AppColors.textLo,
                                        fontSize: 13,
                                      ),
                                    ),
                                    Expanded(
                                      child: Text(
                                        _builtInGuideLabel(l10n)!,
                                        style: const TextStyle(
                                          color: AppColors.textLo,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            for (var i = 0; i < _epgControllers.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: _EpgGuideRow(
                                  // Key by the controller so a surviving row
                                  // keeps its state when another is pruned and
                                  // the positions below it renumber.
                                  key: ObjectKey(_epgControllers[i]),
                                  controller: _epgControllers[i],
                                  position:
                                      i +
                                      (_builtInGuideLabel(l10n) == null ? 1 : 2),
                                  onSubmitted: _saveEpgGuides,
                                ),
                              ),
                            if (_epgError != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                                child: Text(
                                  _epgError!,
                                  style: const TextStyle(
                                    color: AppColors.danger,
                                  ),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  OutlinedButton.icon(
                                    // The cap counts the built-in guide, so the
                                    // editor offers one fewer row when there is
                                    // one.
                                    onPressed:
                                        _epgControllers.length >=
                                            kMaxEpgGuides -
                                                (_builtInGuideLabel(l10n) == null
                                                    ? 0
                                                    : 1)
                                        ? null
                                        : _addEpgGuide,
                                    icon: const Icon(Icons.add),
                                    label: Text(l10n.sourceSettingsAddGuide),
                                  ),
                                  FilledButton.icon(
                                    onPressed: _saveEpgGuides,
                                    icon: const Icon(Icons.save_outlined),
                                    label: Text(
                                      l10n.sourceSettingsSaveEpgGuides,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // Only for an M3U source whose URL carries Xtream
                            // credentials. The load-time upgrade already converts
                            // local sources silently; this is how a **cloud-managed**
                            // one gets there, since that path deliberately leaves
                            // panel-owned sources alone (a pull would revert it) —
                            // and it is the one place the user can ask for it
                            // explicitly and then push.
                            if (couldBeXtreamPanel(_config)) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                                child: Text(
                                  l10n.sourceSettingsSourceTypeHeading,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                                child: Text(
                                  l10n.sourceSettingsSourceTypeHint,
                                  style: const TextStyle(
                                    color: AppColors.textLo,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              _UpgradeToXtreamTile(
                                busy: _upgrading,
                                onTap: _upgradeToXtream,
                              ),
                            ],
                            if (_config.kind == SourceKind.xtream) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                                child: Text(
                                  l10n.sourceSettingsStreamFormatHeading,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                                child: Text(
                                  l10n.sourceSettingsStreamFormatHeadingHint,
                                  style: const TextStyle(
                                    color: AppColors.textLo,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              _StreamFormatTile(
                                value: _streamExtension,
                                onTap: _cycleStreamExtension,
                              ),
                              _DirectSourceTile(
                                value: _useDirectUrl,
                                onTap: _toggleDirectUrl,
                              ),
                            ],
                          ],
                        ),
                      ),
                      ..._sectionSlivers(
                        l10n.sourceSettingsLiveTvHeading,
                        ContentKind.live,
                        l10n,
                      ),
                      ..._sectionSlivers(
                        l10n.sourcesMoviesHeading,
                        ContentKind.movie,
                        l10n,
                      ),
                      ..._sectionSlivers(
                        l10n.sourcesSeriesHeading,
                        ContentKind.series,
                        l10n,
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 32)),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  /// One kind's section: an eager header plus the rows, built on demand.
  ///
  /// The hidden set is resolved **once here**, not per row —
  /// [SourceConfig.hiddenCategoryIds] rebuilds a `Set` from the stored settings
  /// on every call, and the row builder runs per visible row per frame.
  List<Widget> _sectionSlivers(
    String title,
    ContentKind kind,
    AppLocalizations l10n,
  ) {
    final items = _filtered(kind);
    final total = _all(kind).length;
    final hidden = _effectiveHidden(kind);
    const horizontal = EdgeInsets.symmetric(horizontal: 12);
    return [
      SliverPadding(
        padding: horizontal,
        sliver: SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 16, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (items.isNotEmpty) ...[
                  _BulkButton(
                    label: l10n.sourceSettingsShowAll,
                    icon: Icons.visibility,
                    dense: true,
                    onTap: () => _bulkSection(kind, hide: false),
                  ),
                  const SizedBox(width: 6),
                  _BulkButton(
                    label: l10n.sourceSettingsHideAll,
                    icon: Icons.visibility_off_outlined,
                    dense: true,
                    onTap: () => _bulkSection(kind, hide: true),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      SliverPadding(
        padding: horizontal,
        sliver: items.isEmpty
            ? SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                  child: Text(
                    total == 0
                        ? l10n.sourceSettingsNoCategoriesYet
                        : l10n.sourceSettingsNoCategoriesMatch,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ),
              )
            : SliverList.builder(
                itemCount: items.length,
                itemBuilder: (context, i) {
                  final item = items[i];
                  return _CategoryToggleRow(
                    title: item.title,
                    enabled: !hidden.contains(item.id),
                    onToggle: () => _toggle(kind, item.id),
                  );
                },
              ),
      ),
    ];
  }
}

/// A compact pill action used for the Show all / Hide all controls. D-pad
/// navigable via [FocusableCard], matching [_CategoryToggleRow].
class _BulkButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool dense;
  final VoidCallback onTap;

  const _BulkButton({
    required this.label,
    required this.icon,
    required this.onTap,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: dense ? 10 : 12,
          vertical: dense ? 7 : 10,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: dense ? 16 : 18, color: AppColors.textLo),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: AppColors.textHi,
                fontSize: dense ? 12 : 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "OK to cycle" tri-state row for the per-source Xtream stream format
/// override (`SourceConfig.settings['streamExtension']`). A single focus
/// stop, like [_CategoryToggleRow]; OK/tap cycles Automatic → .ts → .m3u8.
/// [value] is `null` for "unset" — kept distinct from an explicit choice so
/// merely opening this screen never pins a source away from the platform
/// default.
/// Offers the verified M3U → Xtream upgrade. Shown only when the playlist URL
/// carries Xtream credentials; the panel is contacted on tap, never before, so
/// opening this screen costs no network for a source that will never qualify.
class _UpgradeToXtreamTile extends StatelessWidget {
  final bool busy;
  final VoidCallback onTap;

  const _UpgradeToXtreamTile({required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FocusableCard(
      onTap: busy ? () {} : onTap,
      scrollOnFocus: false,
      debugLabel: 'sourceSettings.upgradeXtream',
      semanticsLabel: l10n.sourceSettingsUpgradeSemantics,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.upgrade, size: 20, color: AppColors.textLo),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.sourceSettingsUpgradeTitle),
                  Text(
                    l10n.sourceSettingsUpgradeSubtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textLo,
                    ),
                  ),
                ],
              ),
            ),
            if (busy)
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Text(
                l10n.sourceSettingsUpgradeAction,
                style: const TextStyle(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Cycles the per-source buffering preset, in the same one-focus-target shape
/// as [_StreamFormatTile] — OK advances, so a D-pad needs no sub-menu.
///
/// Takes effect on the next playback start rather than immediately: ExoPlayer's
/// `LoadControl` is a build-time argument, and mpv's cache options are applied
/// when the player is configured. The hint says so rather than leaving the user
/// to wonder why the current stream did not change.
/// One section's on/off row (Live / Movies / Series) for **this source**.
class _SectionToggleTile extends StatelessWidget {
  final ContentKind kind;
  final bool visible;
  final VoidCallback onTap;

  const _SectionToggleTile({
    required this.kind,
    required this.visible,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = switch (kind) {
      ContentKind.live => l10n.sourceSettingsLiveSection,
      ContentKind.movie => l10n.sourceSettingsMoviesSection,
      _ => l10n.sourceSettingsSeriesSection,
    };
    final hint = switch (kind) {
      ContentKind.live => l10n.sourceSettingsLiveSectionHint,
      ContentKind.movie => l10n.sourceSettingsMoviesSectionHint,
      _ => l10n.sourceSettingsSeriesSectionHint,
    };
    final state = visible ? l10n.commonOn : l10n.commonOff;
    return FocusableCard(
      onTap: onTap,
      semanticsLabel: l10n.sourceSettingsToggleSemantics(
        label,
        visible ? l10n.stateLowerOn : l10n.stateLowerOff,
        hint,
        visible ? l10n.stateLowerOff : l10n.stateLowerOn,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              switch (kind) {
                ContentKind.live => Icons.live_tv_rounded,
                ContentKind.movie => Icons.movie_outlined,
                _ => Icons.tv_outlined,
              },
              size: 20,
              color: visible ? null : AppColors.textLo,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sourceSettingsTileTitle(label, state),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ResumeOnLaunchTile extends StatelessWidget {
  final bool enabled;
  final VoidCallback onTap;

  const _ResumeOnLaunchTile({required this.enabled, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = l10n.sourceSettingsResumeTitle;
    final hint = l10n.sourceSettingsResumeHint;
    return FocusableCard(
      onTap: onTap,
      semanticsLabel: l10n.sourceSettingsToggleSemantics(
        label,
        enabled ? l10n.stateLowerOn : l10n.stateLowerOff,
        hint,
        enabled ? l10n.stateLowerOff : l10n.stateLowerOn,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              enabled ? Icons.restore_outlined : Icons.restore,
              size: 20,
              color: enabled ? null : AppColors.textLo,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sourceSettingsTileTitle(
                      label,
                      enabled ? l10n.commonOn : l10n.commonOff,
                    ),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChannelDwellTile extends StatelessWidget {
  final ChannelDwell dwell;
  final VoidCallback onTap;

  const _ChannelDwellTile({required this.dwell, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = l10n.sourceSettingsDwellTitle;
    final value = l10n.secondsShort(dwell.seconds);
    final hint = l10n.sourceSettingsDwellHint;
    return FocusableCard(
      onTap: onTap,
      semanticsLabel: l10n.sourceSettingsDwellSemantics(value, hint),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.timer_outlined, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sourceSettingsTileTitle(label, value),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _dwellHint(l10n, dwell),
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _dwellHint(AppLocalizations l10n, ChannelDwell dwell) =>
    switch (dwell) {
      ChannelDwell.seconds5 => l10n.dwellVeryFastHint,
      ChannelDwell.seconds10 => l10n.dwellDefaultHint,
      ChannelDwell.seconds15 ||
      ChannelDwell.seconds20 => l10n.dwellRelaxedHint,
      ChannelDwell.seconds30 => l10n.dwellSlowHint,
      ChannelDwell.seconds60 => l10n.dwellVerySlowHint,
    };

String _bufferLabel(AppLocalizations l10n, BufferPreset preset) =>
    switch (preset) {
      BufferPreset.low => l10n.bufferSmall,
      BufferPreset.normal => l10n.bufferNormal,
      BufferPreset.high => l10n.bufferLarge,
      BufferPreset.max => l10n.bufferExtraLarge,
    };

String _bufferHint(AppLocalizations l10n, BufferPreset preset) =>
    switch (preset) {
      BufferPreset.low => l10n.bufferSmallHint,
      BufferPreset.normal => l10n.bufferNormalHint,
      BufferPreset.high => l10n.bufferLargeHint,
      BufferPreset.max => l10n.bufferExtraLargeHint,
    };

String _refreshLabel(AppLocalizations l10n, SourceRefreshInterval interval) =>
    switch (interval) {
      SourceRefreshInterval.atStartup => l10n.refreshAtStartup,
      SourceRefreshInterval.every6h => l10n.refreshEvery6Hours,
      SourceRefreshInterval.every12h => l10n.refreshEvery12Hours,
      SourceRefreshInterval.every24h => l10n.refreshEvery24Hours,
      SourceRefreshInterval.every48h => l10n.refreshEvery48Hours,
    };

class _RefreshIntervalTile extends StatelessWidget {
  final SourceRefreshInterval interval;
  final VoidCallback onTap;

  const _RefreshIntervalTile({required this.interval, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = l10n.sourceSettingsRefreshTitle;
    final value = _refreshLabel(l10n, interval);
    final hint = l10n.sourceSettingsRefreshHint;
    return FocusableCard(
      onTap: onTap,
      semanticsLabel: l10n.sourceSettingsRefreshSemantics(
        value,
        hint,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.sync_outlined, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sourceSettingsTileTitle(label, value),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BufferPresetTile extends StatelessWidget {
  final BufferPreset preset;
  final VoidCallback onTap;

  const _BufferPresetTile({required this.preset, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final value = _bufferLabel(l10n, preset);
    final hint = _bufferHint(l10n, preset);
    return FocusableCard(
      onTap: onTap,
      semanticsLabel: l10n.sourceSettingsBufferSemantics(value, hint),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.speed_outlined, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sourceSettingsBufferValue(value),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Toggles per-source metadata enrichment (`SourceConfig.enrichMetadata`).
///
/// The same one-focus-target shape as [_ResumeOnLaunchTile]: OK/tap flips it,
/// so a D-pad needs no sub-menu. Off means this source's movies and series are
/// shown exactly as the panel lists them — no TMDB/TVDB lookups for posters,
/// overviews or ratings. The global `MetadataConfig.autoEnrich` still gates the
/// whole pipeline; this is the per-source switch beside it.
class _EnrichMetadataTile extends StatelessWidget {
  final bool enabled;
  final VoidCallback onTap;

  const _EnrichMetadataTile({required this.enabled, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = l10n.sourceSettingsEnrichTitle;
    final hint = l10n.sourceSettingsEnrichHint;
    return FocusableCard(
      onTap: onTap,
      semanticsLabel: l10n.sourceSettingsToggleSemantics(
        label,
        enabled ? l10n.stateLowerOn : l10n.stateLowerOff,
        hint,
        enabled ? l10n.stateLowerOff : l10n.stateLowerOn,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              enabled ? Icons.auto_awesome : Icons.auto_awesome_outlined,
              size: 20,
              color: enabled ? null : AppColors.textLo,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sourceSettingsTileTitle(
                      label,
                      enabled ? l10n.commonOn : l10n.commonOff,
                    ),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Whether the panel's own `direct_source` / `stream_url` is used verbatim for
/// live playback, instead of a URL composed from `stream_id`.
///
/// A **separate** tile from [_StreamFormatTile], not another step of its
/// cycle, because the two answer different questions: the format tile decides
/// which container a *composed* URL asks for, and there is nothing for a
/// composed URL to ask when the panel has already spelled the whole address
/// out. Merging them would have meant a "format" that is really a "don't build
/// a URL" state, and an explicit `.ts`/`.m3u8` choice would silently have no
/// effect on a direct one.
///
/// Off by default, and the copy says why: a direct URL is whatever the reseller
/// baked in at catalog-fetch time, which on many panels is a CDN token that
/// expires, whereas the app re-requests the composed URL at play time.
class _DirectSourceTile extends StatelessWidget {
  final bool value;
  final VoidCallback onTap;

  const _DirectSourceTile({required this.value, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FocusableCard(
      onTap: onTap,
      scrollOnFocus: false,
      debugLabel: 'sourceSettings.directSource',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.link, size: 20, color: AppColors.textLo),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.directSourceTitle),
                  Text(
                    value ? l10n.directSourceOnHint : l10n.directSourceOffHint,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textLo,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              value ? l10n.commonOn : l10n.commonOff,
              style: TextStyle(
                color: value ? AppColors.accent : AppColors.textLo,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StreamFormatTile extends StatelessWidget {
  final String? value;
  final VoidCallback onTap;

  const _StreamFormatTile({required this.value, required this.onTap});

  String _valueLabel(AppLocalizations l10n) => switch (value) {
    'ts' => l10n.streamFormatTs,
    'm3u8' => l10n.streamFormatM3u8,
    _ => l10n.streamFormatAuto,
  };

  String _hint(AppLocalizations l10n) => switch (value) {
    'ts' => l10n.streamFormatTsHint,
    'm3u8' => l10n.streamFormatM3u8Hint,
    // "Automatic" now means the panel's own answer first, so saying only
    // "this device's default" would misdescribe what is about to happen.
    _ => l10n.streamFormatAutoHint,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FocusableCard(
      onTap: onTap,
      scrollOnFocus: false,
      debugLabel: 'sourceSettings.streamFormat',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.swap_horiz, size: 20, color: AppColors.textLo),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.sourceSettingsStreamFormatTitle),
                  Text(
                    _hint(l10n),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textLo,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              _valueLabel(l10n),
              style: const TextStyle(
                color: AppColors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryToggleRow extends StatelessWidget {
  final String title;
  final bool enabled;
  final VoidCallback onToggle;

  const _CategoryToggleRow({
    required this.title,
    required this.enabled,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onToggle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: enabled ? AppColors.textHi : AppColors.textLo,
                  fontWeight: enabled ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              enabled ? Icons.visibility : Icons.visibility_off_outlined,
              size: 20,
              color: enabled ? AppColors.accent : AppColors.line,
            ),
          ],
        ),
      ),
    );
  }
}

/// One editable extra-guide URL, with its position and a clear affordance.
///
/// **The clear is `TvTextField`'s own, not a sibling `IconButton`.** A Material
/// icon button beside the field is focusable in the abstract, but it is not the
/// pattern this app's TV surfaces use, and it inherits none of the work behind
/// the built-in one: its own focus node, a focus indicator that paints from
/// `hasFocus` rather than from `FocusManager.highlightMode` (which starts as
/// `touch` on Android, so the ring can simply never appear), reachability with
/// a single Right from the cell, and the Back-ladder rung that peels off it.
/// Getting those right by hand, per control, is exactly the drift
/// `docs/tv-navigation.md` exists to prevent.
///
/// So a guide is removed by clearing it and saving — an empty row is skipped on
/// save and pruned from the editor afterwards. That also makes the affordance
/// mean what it says everywhere else in the app rather than being a "remove"
/// wearing a clear icon.
class _EpgGuideRow extends StatefulWidget {
  const _EpgGuideRow({
    super.key,
    required this.controller,
    required this.position,
    required this.onSubmitted,
  });

  final TextEditingController controller;

  /// This guide's place in the priority order, counting the built-in guide.
  final int position;

  final Future<void> Function() onSubmitted;

  @override
  State<_EpgGuideRow> createState() => _EpgGuideRowState();
}

class _EpgGuideRowState extends State<_EpgGuideRow> {
  @override
  void initState() {
    super.initState();
    // The clear affordance appears and disappears with the text, so the row
    // has to rebuild when the text changes — including changes this row did
    // not cause (the clear itself).
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return TvTextField(
      controller: widget.controller,
      hintText: 'http://.../guide.xml or .xml.gz',
      label: AppLocalizations.of(
        context,
      ).sourceSettingsGuideLabel(widget.position),
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => widget.onSubmitted(),
      showClear: widget.controller.text.isNotEmpty,
      onClear: widget.controller.clear,
    );
  }
}
