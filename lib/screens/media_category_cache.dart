import '../data/app_settings_store.dart';

/// In-memory copy of the remembered tab categories, filled once at boot.
///
/// Two consumers, one reason: a tab restores its category **synchronously** on
/// its first build, because an `await` on the keychain there would either delay
/// the first provider fetch (`MediaTabController.load()`) or flash "All" for a
/// frame before the stored group arrives (the live sidebar and its phone
/// dropdown). Both read the map, not the keychain.
final Map<String, String?> _mediaCache = {};
final Map<String, String?> _liveCache = {};

/// Per source/kind "hide watched" preference, filled at boot beside the
/// categories so a tab restores it synchronously on its first build.
final Map<String, bool> _hideWatchedCache = {};

String _key(String sourceId, String kind) => '$sourceId\u0000$kind';

/// The category the user last browsed for this source/kind, or null for "All".
String? cachedMediaCategory(String sourceId, String kind) =>
    _mediaCache[_key(sourceId, kind)];

/// Keeps the cache in step when the user switches category.
void cacheMediaCategory(String sourceId, String kind, String? categoryId) {
  _mediaCache[_key(sourceId, kind)] = categoryId;
}

/// The live category the user last browsed for this source, or null for "All".
String? cachedLiveCategory(String sourceId) => _liveCache[sourceId];

/// Whether the media grid for this source/kind hides watched titles.
///
/// Defaults to `false` — the pre-toggle behaviour, and what an install that
/// never touched the button must keep.
bool cachedHideWatched(String sourceId, String kind) =>
    _hideWatchedCache[_key(sourceId, kind)] ?? false;

/// Keeps the cache in step when the user toggles "hide watched".
void cacheHideWatched(String sourceId, String kind, bool hidden) {
  _hideWatchedCache[_key(sourceId, kind)] = hidden;
}

/// Keeps the live half in step when the user switches category.
void cacheLiveCategory(String sourceId, String? categoryId) {
  _liveCache[sourceId] = categoryId;
}

/// Test isolation: the caches are process-wide by design, so a suite that
/// constructs several screens for the same demo source must start each case
/// from "nothing remembered".
void resetMediaCategoryCacheForTest() {
  _mediaCache.clear();
  _liveCache.clear();
  _hideWatchedCache.clear();
}

/// Reads the remembered categories and "hide watched" flags for every source,
/// once, at boot.
///
/// Three keychain reads per source for the media tabs (category and
/// hide-watched per kind) plus one for live. Failures
/// are swallowed: an unreadable preference simply means "All" for that tab.
///
/// **All reads are issued at once** — they are independent keys, and this runs
/// on the path to the first frame. The sequential version cost `3 * sources`
/// platform-channel round trips end to end (each one a Keystore decrypt), which
/// was the single longest part of boot on a phone with a handful of sources.
/// Writes go to distinct keys of two process-wide maps, so concurrency is safe;
/// ordering is irrelevant because nothing reads the caches until `runApp`.
Future<void> preloadTabCategoryPrefs(Iterable<String> sourceIds) async {
  const settings = AppSettingsStore();
  final ids = sourceIds.toList(growable: false);
  await Future.wait([
    for (final sourceId in ids) ...[
      for (final kind in const ['movie', 'series']) ...[
        settings
            .mediaCategory(sourceId, kind)
            .then((value) => cacheMediaCategory(sourceId, kind, value))
            .catchError((Object _) => cacheMediaCategory(sourceId, kind, null)),
        settings
            .hideWatchedMedia(sourceId, kind)
            .then((value) => cacheHideWatched(sourceId, kind, value))
            .catchError((Object _) => cacheHideWatched(sourceId, kind, false)),
      ],
      settings
          .liveCategory(sourceId)
          .then((value) => cacheLiveCategory(sourceId, value))
          .catchError((Object _) => cacheLiveCategory(sourceId, null)),
    ],
  ]);
}
