import 'dart:math';

import 'demo_source.dart';
import 'm3u_source.dart';
import 'refresh_interval.dart';
import 'source.dart';
import 'stalker_source.dart';
import 'xtream_source.dart';

enum SourceKind { stalker, xtream, m3u, demo }

final _uuidRe = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

/// Whether [s] looks like a canonical UUID. Cloud `sources.id` is a Postgres
/// `uuid`; locally-minted ids must match this shape to round-trip via push.
bool isUuid(String s) => _uuidRe.hasMatch(s);

/// A fresh random (v4) UUID for a newly created source, so the same id is usable
/// locally and in the cloud `sources` table. Uses [Random.secure].
String newSourceId() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40; // version 4
  b[8] = (b[8] & 0x3f) | 0x80; // RFC 4122 variant
  final hex = b.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// A saved, serializable provider configuration. [build] turns it into a live
/// [Source]. Stored (including credentials) via the SourceStore.
class SourceConfig {
  final String id;
  final SourceKind kind;
  final String label;
  final Map<String, String> fields;

  /// Per-source user preferences (not credentials) — e.g. hidden categories.
  /// Kept separate from [fields] so [build] never sees them and they can ride
  /// the source row into the cloud as a single `settings` blob. Free-form so new
  /// preferences don't require schema changes.
  final Map<String, dynamic> settings;

  const SourceConfig({
    required this.id,
    required this.kind,
    required this.label,
    required this.fields,
    this.settings = const {},
  });

  /// Whether [other] would leave every **cached catalog row** for this source
  /// exactly as it is.
  ///
  /// The cache is keyed by [id], and the rows in it are built from [kind] and
  /// [fields] alone — credentials, playlist URL, and the EPG guide URLs
  /// (`epgUrl`/`epgUrls`, which is why editing a guide list *does* change it and
  /// has to re-ingest). Everything in [settings] is read either at play time or
  /// by the UI, never while building the catalog: hidden categories, the
  /// catch-up overrides, aspect mode, buffer preset, the resume preference, and
  /// the Xtream `useDirectUrl`/`streamExtension` levers (those are resolved per
  /// channel from `extra` by `directUrlFor`/`liveExtensionFor`).
  ///
  /// This is the predicate that lets `HomeShell._loadActive` hand a settings
  /// edit to the repository it already has instead of rebuilding one over an
  /// unchanged cache — a new repository re-runs the whole channel load and EPG
  /// refresh, which is the multi-second wait a category toggle should never cost.
  bool hasSameCatalogInputs(SourceConfig other) =>
      id == other.id && kind == other.kind && _sameFields(fields, other.fields);

  /// Settings keys [build] turns into constructor arguments, i.e. the ones a
  /// *built* [Source] can never learn later. Keep in step with [build]: a key
  /// read there and missing here leaves a stale source in place until the next
  /// rebuild (a source switch, a profile switch, an activation).
  static const _sourceReadSettings = {
    'catchupTimezone',
    'catchupOffsetMinutes',
    'catchupMaxDays',
    // The two Xtream levers, resolved per channel at play time rather than
    // while ingesting — see `directUrlFor`/`liveExtensionFor`.
    'streamExtension',
    'useDirectUrl',
  };

  /// Whether a [Source] built from this config would behave exactly like one
  /// built from [other] — the second half of `HomeShell._loadActive`'s reuse
  /// decision, after [hasSameCatalogInputs] has said the cache is still valid.
  ///
  /// True for the edits the source-settings screen makes most often: a hidden
  /// category, the aspect mode, the buffer preset, the resume preference. Those
  /// are read by the UI, so the loaded repository can keep the source it already
  /// has — nothing to swap, nothing to retire. False when something [build] bakes
  /// in moved instead: a catch-up override, an Xtream lever, or the label
  /// (`displayName`, which the player badge and zap banner print). That is when
  /// the repository is reused but handed a freshly built source.
  bool sameSourceInputs(SourceConfig other) =>
      hasSameCatalogInputs(other) &&
      label == other.label &&
      _sameSettings(other, _sourceReadSettings);

  bool _sameSettings(SourceConfig other, Set<String> keys) {
    for (final key in keys) {
      if (settings[key] != other.settings[key]) return false;
    }
    return true;
  }

  /// Content equality for the credential/URL map. `Map` has no `==` by content,
  /// and [package:collection] is not a direct dependency here.
  static bool _sameFields(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  Source build() {
    // The user-assigned label is the canonical display name everywhere it's shown
    // (app bar, player badge, logs); fall back to each source's derived name when
    // it's blank.
    //
    // Everything read out of [settings] below — the catch-up overrides, the two
    // Xtream levers — is listed in [_sourceReadSettings]: those are baked into
    // the built source, so a change to one of them cannot be served by reusing
    // the source an already-loaded repository holds.
    final name = label.trim().isEmpty ? null : label.trim();
    final catchupTimezone = settings['catchupTimezone']?.toString();
    final catchupOffsetMinutes = int.tryParse(
      '${settings['catchupOffsetMinutes'] ?? ''}',
    );
    final catchupMaxDays = int.tryParse('${settings['catchupMaxDays'] ?? ''}');
    switch (kind) {
      case SourceKind.stalker:
        return StalkerSource(
          sourceId: id,
          portal: fields['portal']!,
          mac: fields['mac']!,
          extraEpgUrls: extraEpgUrls,
          catchupTimezone: catchupTimezone,
          catchupOffsetMinutes: catchupOffsetMinutes,
          catchupMaxDays: catchupMaxDays,
          displayName: name,
        );
      case SourceKind.xtream:
        return XtreamSource(
          sourceId: id,
          host: fields['host']!,
          username: fields['username']!,
          password: fields['password']!,
          // Per-source escape hatch over the platform default (`ts`, or `m3u8`
          // on iOS so live routes to AVPlayer rather than the SDR mpv
          // fallback — docs/ios.md "The `streamExtension` lever"). Needed
          // because a panel that doesn't serve the chosen container answers
          // 404, which is a dead channel rather than a degraded one; an
          // unrecognised value falls back to the platform default.
          streamExtension: settings['streamExtension']?.toString(),
          // Off unless the value is exactly `true` — this blob is user-
          // editable and rides the source row into the cloud, so an absent or
          // malformed value must never read as "on".
          useDirectUrl: settings['useDirectUrl'] == true,
          extraEpgUrls: extraEpgUrls,
          playlistExpiryHint: fields['playlistExpiryHint'],
          catchupTimezone: catchupTimezone,
          catchupOffsetMinutes: catchupOffsetMinutes,
          catchupMaxDays: catchupMaxDays,
          displayName: name,
        );
      case SourceKind.m3u:
        return M3uSource(
          sourceId: id,
          playlistUrl: fields['playlistUrl']!,
          epgUrl: _opt('epgUrl'),
          extraEpgUrls: extraEpgUrls,
          userAgent: _opt('userAgent'),
          catchupTimezone: catchupTimezone,
          catchupOffsetMinutes: catchupOffsetMinutes,
          catchupMaxDays: catchupMaxDays,
          displayName: name,
        );
      case SourceKind.demo:
        return DemoSource(sourceId: id, displayName: name);
    }
  }

  /// Cache namespace used by releases before PR4. Read only during the atomic
  /// migration to [id]; never use this as a new persisted identity.
  String get legacyCacheId => switch (kind) {
    SourceKind.stalker => 'stalker:${fields['portal']}|${fields['mac']}',
    SourceKind.xtream =>
      'xtream:${_legacyXtreamBase(fields['host'] ?? '')}|${fields['username']}',
    SourceKind.m3u => 'm3u:${fields['playlistUrl']}',
    SourceKind.demo => 'demo',
  };

  String? _opt(String key) {
    final v = fields[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Per-channel aspect pins: `{channel or media id: mode label}`.
  ///
  /// A pin is a **deliberate exception to the device-wide mode** — the user held
  /// the aspect button on one channel and picked a framing just for it (a 4:3
  /// SD channel stretched edge to edge, say). Stored in the source's `settings`
  /// so it rides the existing cloud row, and keyed by the item id rather than
  /// the channel *number*, which a provider may reuse.
  Map<String, String> get aspectPins {
    final raw = settings['aspectPins'];
    if (raw is! Map) return const {};
    final pins = <String, String>{};
    raw.forEach((key, value) {
      if (key is String && value is String && value.isNotEmpty) {
        pins[key] = value;
      }
    });
    return pins;
  }

  /// The pinned mode for [itemKey] (a channel id or a media item id), or null
  /// when it follows the device-wide mode.
  String? aspectPinFor(String itemKey) => aspectPins[itemKey];

  /// [settings] with [itemKey]'s pin set to [label], or cleared when null.
  ///
  /// Removing the last pin removes the key entirely, so a source that never
  /// pinned anything keeps a byte-identical `settings` blob (the same rule
  /// [channelDwell] follows).
  Map<String, dynamic> settingsWithAspectPin(String itemKey, String? label) {
    final pins = Map<String, String>.of(aspectPins);
    if (label == null || label.isEmpty) {
      pins.remove(itemKey);
    } else {
      pins[itemKey] = label;
    }
    final next = Map<String, dynamic>.of(settings);
    if (pins.isEmpty) {
      next.remove('aspectPins');
    } else {
      next['aspectPins'] = pins;
    }
    return next;
  }

  /// The aspect mode this source's player last used, as the mode's label
  /// (`Fit`/`Fill`/`Stretch`/`16:9`/`4:3`), or null if the user has never
  /// chosen one — in which case the player picks a platform-appropriate
  /// default.
  ///
  /// **Legacy:** the mode used to be per source. New builds keep one device-wide
  /// mode ([playerAspectLabel]) and only per-channel pins here; this getter is
  /// still read as a one-time fallback so an existing choice is not silently
  /// discarded.
  String? get aspectModeLabel {
    final value = settings['aspectMode']?.toString();
    return (value == null || value.isEmpty) ? null : value;
  }

  /// How much media the players hold ahead of playback for this source, as
  /// the stored preset name (`low`/`normal`/`high`/`max`; anything else,
  /// including a value a newer build wrote, reads as `normal`).
  ///
  /// Lives in `settings` rather than `fields` because it is a plain preference,
  /// not a credential — so it rides the source row into the cloud like the
  /// catch-up overrides and `streamExtension` do. Kept as the raw name here so
  /// this layer needs no dependency on `lib/player/`; callers parse it with
  /// `bufferPresetFromName`. The accepted set below is therefore a hand-kept
  /// mirror of `BufferPreset` — a preset missing from it reads as `normal`
  /// here while the players honour it, so extend both together.
  String get bufferPresetName {
    final value = settings['bufferPreset']?.toString().toLowerCase();
    return const {'low', 'normal', 'high', 'max'}.contains(value)
        ? value!
        : 'normal';
  }

  /// Whether launching into this source puts the cursor back on the channel
  /// this device was last watching (and starts its preview, where a preview is
  /// drawn).
  ///
  /// **On unless it is explicitly off**, which is the opposite of every other
  /// toggle in the app and deliberate: a resume feature nobody notices is not a
  /// feature. It also means an untouched source serializes *exactly* as it did
  /// before the setting existed — only `false` is ever written — so it adds no
  /// cloud churn and needs no migration.
  ///
  /// Anything a newer build wrote, or a value this one does not recognise,
  /// reads as on rather than off: the failure mode of a mangled preference
  /// should be the default behaviour, not a silent loss of the feature.
  ///
  /// The *record* of which channel that was is deliberately not here — see
  /// `LastChannelStore` for why a last-watched channel is device-local and must
  /// never ride the source row into the cloud.
  bool get autoResumeLastChannel => settings['autoResumeLastChannel'] != false;

  /// Whether this source's VOD items are enriched from TMDB/TVDB/MDBList.
  ///
  /// **On unless explicitly off**, like [autoResumeLastChannel]: a source nobody
  /// touched keeps serializing byte-for-byte, and only `false` is ever written —
  /// so it adds no cloud churn and needs no migration.
  ///
  /// This is the per-source off-switch; the global `MetadataConfig.autoEnrich`
  /// still gates the whole pipeline, and the two are ANDed by `HomeShell` when
  /// it builds the repository. Exists because a provider whose catalogue already
  /// carries posters/overviews — or one the user does not want a TMDB round-trip
  /// for — has no reason to spend the lookups, and the result is cached
  /// per-item so turning it off later is not just cosmetic.
  bool get enrichMetadata => settings['enrichMetadata'] != false;

  /// How often this source's catalogue (live channels + VOD) is refreshed
  /// automatically. **Channels and VOD only — never the EPG**, which has its own
  /// freshness window; see [SourceRefreshInterval].
  ///
  /// Read at scheduling time, never by [build], so changing it does not invalidate
  /// the loaded catalogue and keeps the repository's identity (see
  /// [hasSameCatalogInputs]). Absent reads as the default (every 24 hours).
  SourceRefreshInterval get refreshInterval =>
      SourceRefreshInterval.parse(settings['refreshInterval']);

  /// How long the auto-switch shortcut rests on each channel, in seconds, as
  /// the stored number (see `player/channel_dwell.dart` for the ladder and
  /// `channelDwellFromSeconds` for the parse).
  ///
  /// **Absent means the default, and only a non-default is ever written**, so a
  /// source nobody touched serializes exactly as it did before this setting
  /// existed — no cloud churn, no migration. Kept as a raw [int?] rather than the
  /// enum for the same reason [bufferPresetName] is: this layer must not depend
  /// on `lib/player/`, so the ladder lives beside the feature that will read it
  /// and callers parse it.
  int? get channelDwellSeconds {
    final value = settings['channelDwellSeconds'];
    return value is int ? value : int.tryParse('${value ?? ''}'.trim());
  }

  /// Extra XMLTV guide URLs, one per line in `fields['epgUrls']`.
  ///
  /// A newline-separated blob rather than JSON because [fields] is
  /// `Map<String, String>` and a URL cannot contain a newline, so the encoding
  /// is unambiguous without an escaping layer the panel would have to mirror.
  ///
  /// A **new** key rather than a list-shaped `epgUrl`: `epgUrl` is read as a
  /// single URL by every already-published build, and those builds pull this
  /// source from the cloud. Widening it in place would hand them a blob they'd
  /// fetch as one URL and lose their guide over; leaving `epgUrl` alone means
  /// an older build keeps working on the first guide and simply doesn't see the
  /// rest. It is a **secret** key (see `secret_keys.dart`) — these URLs carry
  /// provider credentials as often as the playlist does.
  List<String> get extraEpgUrls {
    final raw = fields['epgUrls'];
    if (raw == null || raw.isEmpty) return const [];
    return [
      for (final line in raw.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];
  }

  SourceConfig copyWith({
    String? id,
    SourceKind? kind,
    String? label,
    Map<String, String>? fields,
    Map<String, dynamic>? settings,
  }) => SourceConfig(
    id: id ?? this.id,
    kind: kind ?? this.kind,
    label: label ?? this.label,
    fields: fields ?? this.fields,
    settings: settings ?? this.settings,
  );

  /// Category ids the user has hidden for [kind] (live channels / movies /
  /// series). Empty when nothing is hidden. Reads the JSON-shaped
  /// `settings['hiddenCategories'][kind.name]`.
  Set<String> hiddenCategoryIds(ContentKind kind) {
    final hidden = settings['hiddenCategories'];
    if (hidden is! Map) return const {};
    final list = hidden[kind.name];
    if (list is! List) return const {};
    return list.map((e) => e.toString()).toSet();
  }

  /// Category ids the user left **visible** for [kind] when they hid something.
  ///
  /// `null` is the normal "no allowlist" state: nothing has been hidden, so
  /// every category the provider offers is visible. A set (including an empty
  /// one) means the user has configured hiding, and a category id absent from
  /// it is treated as hidden - that is what makes a **new** provider category
  /// stay hidden instead of quietly appearing. See
  /// `effectiveHiddenCategoryIds` in `lib/data/category_visibility.dart`.
  Set<String>? visibleCategoryIds(ContentKind kind) {
    final allow = settings['visibleCategories'];
    if (allow is! Map) return null;
    if (!allow.containsKey(kind.name)) return null;
    final list = allow[kind.name];
    if (list is! List) return <String>{};
    return list.map((e) => e.toString()).toSet();
  }

  /// Section names this source hides — Live / Movies / Series
  /// (`settings['hiddenSections']`, a list of `ContentKind.name`). Empty when
  /// every section is shown, which is the default.
  ///
  /// **Per source, not per app.** A provider that carries no films should not
  /// force an empty Movies tab on every other source in the profile, and a
  /// profile switch brings its own sources with their own sections.
  Set<ContentKind> get hiddenSections {
    final raw = settings['hiddenSections'];
    if (raw is! List) return const {};
    return {
      for (final kind in kContentSections)
        if (raw.contains(kind.name)) kind,
    };
  }

  /// The sections this **kind** can provide at all.
  ///
  /// An M3U playlist carries live channels and films — our parser never builds
  /// a series catalogue from one — so offering it a Series switch would be
  /// offering a tab that can only ever be empty. Xtream and Stalker answer for
  /// all three (a portal may still have nothing in one, which is the server's
  /// business, not the format's).
  List<ContentKind> get providedSections => switch (kind) {
    SourceKind.m3u => const [ContentKind.live, ContentKind.movie],
    SourceKind.stalker ||
    SourceKind.xtream ||
    SourceKind.demo => kContentSections,
  };

  /// The sections this source shows, in tab order: the kinds it can provide,
  /// minus the ones the user hid. **Never empty**: at least one has to stay or
  /// the list would have nothing to draw, so a stored "all hidden" (a
  /// hand-edited config) reads back as everything the source provides.
  List<ContentKind> get visibleSections {
    final hidden = hiddenSections;
    final provided = providedSections;
    final visible = [
      for (final kind in provided)
        if (!hidden.contains(kind)) kind,
    ];
    return visible.isEmpty ? provided : visible;
  }

  /// A copy with the hidden sections replaced by [kinds]. An empty set clears
  /// the key, so a fully-enabled source serializes back to no `settings`.
  SourceConfig withHiddenSections(Set<ContentKind> kinds) {
    final next = <String, dynamic>{...settings};
    final ordered = [
      for (final kind in kContentSections)
        if (kinds.contains(kind)) kind.name,
    ];
    if (ordered.isEmpty) {
      next.remove('hiddenSections');
    } else {
      next['hiddenSections'] = ordered;
    }
    return copyWith(settings: next);
  }

  /// A copy with [kind]'s hidden-category set replaced by [ids]. An empty set
  /// clears the entry (and the whole map when nothing remains hidden) so a
  /// fully-enabled source serializes back to no `settings`.
  SourceConfig withHiddenCategories(ContentKind kind, Set<String> ids) {
    final existing = settings['hiddenCategories'];
    final hidden = <String, dynamic>{
      if (existing is Map)
        for (final entry in existing.entries) entry.key.toString(): entry.value,
    };
    if (ids.isEmpty) {
      hidden.remove(kind.name);
    } else {
      hidden[kind.name] = (ids.toList()..sort());
    }
    final next = <String, dynamic>{...settings};
    if (hidden.isEmpty) {
      next.remove('hiddenCategories');
    } else {
      next['hiddenCategories'] = hidden;
    }
    return copyWith(settings: next);
  }

  /// A copy with [kind]'s hidden set **and** its visible-category allowlist.
  ///
  /// Passing an empty [hidden] clears the allowlist: with nothing hidden, a
  /// category the provider adds later is visible (there is no configuration
  /// that says otherwise). With anything hidden, [visible] is persisted exactly
  /// - including an empty set when every current category is hidden - so a new
  /// id is not in the allowlist and stays hidden.
  SourceConfig withCategoryVisibility(
    ContentKind kind, {
    required Set<String> hidden,
    required Set<String>? visible,
  }) {
    var next = withHiddenCategories(kind, hidden);
    final existing = next.settings['visibleCategories'];
    final allow = <String, dynamic>{
      if (existing is Map)
        for (final entry in existing.entries) entry.key.toString(): entry.value,
    };
    if (hidden.isEmpty) {
      allow.remove(kind.name);
    } else {
      allow[kind.name] = ((visible ?? const <String>{}).toList()..sort());
    }
    final settingsNext = <String, dynamic>{...next.settings};
    if (allow.isEmpty) {
      settingsNext.remove('visibleCategories');
    } else {
      settingsNext['visibleCategories'] = allow;
    }
    return next.copyWith(settings: settingsNext);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'label': label,
    'fields': fields,
    // Omit when empty so legacy/preference-free configs serialize unchanged.
    if (settings.isNotEmpty) 'settings': settings,
  };

  // NOTE: cloud sync now sends the full `fields` (credentials included) in both
  // directions, with the server refusing to blank a stored non-empty value
  // (`merge_preserving_nonempty`). The former `cloudSafeFields` credential-strip
  // projection is intentionally gone; the future opt-in E2EE phase (Phase 3, see
  // docs/cloud-sync.md) will reintroduce a projection that encrypts the locator
  // fields rather than dropping them.

  factory SourceConfig.fromJson(Map<String, dynamic> j) => SourceConfig(
    id: j['id'] as String,
    kind: SourceKind.values.byName(j['kind'] as String),
    label: j['label'] as String,
    fields: Map<String, String>.from(j['fields'] as Map),
    settings: (j['settings'] as Map?)?.cast<String, dynamic>() ?? const {},
  );
}

/// Whether [config] is missing a required credential/locator, i.e. it can't be
/// activated or played. This is exactly the state a cloud pull leaves a source
/// in when the profile is end-to-end encrypted and this device is **locked** (no
/// content key), or when a secret was never provisioned: the broad fields arrive
/// but the secret ones stay empty. Used to fail closed — the sources screen
/// badges such a source and refuses to activate it. Pure; no crypto/network.
bool sourceCredentialsMissing(SourceConfig config) {
  bool blank(String key) => (config.fields[key] ?? '').trim().isEmpty;
  switch (config.kind) {
    case SourceKind.stalker:
      return blank('portal') || blank('mac');
    case SourceKind.xtream:
      return blank('host') || blank('username') || blank('password');
    case SourceKind.m3u:
      return blank('playlistUrl');
    case SourceKind.demo:
      return false;
  }
}

String _legacyXtreamBase(String host) {
  var value = host.trim();
  if (!value.startsWith('http://') && !value.startsWith('https://')) {
    value = 'http://$value';
  }
  if (value.endsWith('/')) value = value.substring(0, value.length - 1);
  return value;
}
