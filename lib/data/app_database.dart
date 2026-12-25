import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as mobile_sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../sources/release_date.dart';
import '../sources/source.dart';
import '../sources/source_identity.dart';
import 'epg_ingest.dart';
import 'diagnostics_log.dart';
import 'load_token.dart';
import 'media_order.dart';
import 'secret_locator_vault.dart';
import 'windows_data_migration.dart';
import 'watch_state.dart';

/// Ownerless favorites bucket: the `profile_id` column default, used before a
/// profile is bound and on a device whose profile was removed.
const String kOwnerlessFavoritesProfile = '';

/// The "no profile" key [LastChannelStore.activeProfileKey] answers with. Treated
/// as ownerless here so a caller can pass that resolver's answer straight in.
const String kNoProfileFavoritesKey = '@none';

/// A saved VOD resume point (see `playback_positions`).
class PlaybackPosition {
  final ContentKind kind;
  final String itemId;
  final Duration position;
  final Duration duration;
  final DateTime updatedAt;

  const PlaybackPosition({
    required this.kind,
    required this.itemId,
    required this.position,
    required this.duration,
    required this.updatedAt,
  });

  /// 0..1 watched fraction (0 when the duration is unknown).
  double get progress => duration > Duration.zero
      ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
      : 0.0;
}

/// Counts and freshness markers for the user-visible cache diagnostics.
class CacheStats {
  final int channels;
  final int programmes;
  final int mediaItems;
  final DateTime? lastChannelRefresh;
  final DateTime? lastEpgRefresh;

  const CacheStats({
    required this.channels,
    required this.programmes,
    required this.mediaItems,
    required this.lastChannelRefresh,
    required this.lastEpgRefresh,
  });
}

class EpgStreamWriteMetrics {
  final Duration providerDuration;
  final Duration databaseDuration;

  const EpgStreamWriteMetrics({
    required this.providerDuration,
    required this.databaseDuration,
  });
}

/// Local SQLite cache of a source's categories, channels, and EPG, keyed by
/// [Source.id], so launches are instant and search/guide work offline.
class AppDatabase {
  final Database _db;
  final SecretLocatorVault _vault;
  AppDatabase._(this._db, this._vault);

  /// The locator vault backing this cache. Exposed so tests can assert on
  /// [SecretLocatorVault.decryptCount] — reading the cache must decrypt
  /// nothing; only [revealChannel]/[revealMediaItem] may.
  @visibleForTesting
  SecretLocatorVault get vault => _vault;

  /// Current schema version. Bump this and add an [onUpgrade] branch whenever
  /// the schema changes.
  ///
  /// Publicly shipped schema versions (repository release tags): 8
  /// (v0.1.0–v0.1.7), 9 (v0.1.8–v0.1.10), 10 (v0.1.11–v0.1.15), 11
  /// (v0.1.16–v0.1.34), 12 (v0.1.35+). Upgrades from those versions are the
  /// supported compatibility claim, pinned by
  /// `test/released_schema_fixtures_test.dart` (fixture → migrate → schema
  /// parity with a fresh install → stable second open). The pre-v8 branches
  /// below never shipped in a tagged release; they are kept as best-effort
  /// repair paths for development-era installs and are exercised only by the
  /// v1/v7 regression tests in `test/persistence_test.dart`.
  ///
  /// Re-entrancy rule: `sqflite` is opened without an `onDowngrade` handler, so
  /// running an *older* build against a newer file silently re-stamps the
  /// version down without undoing anything. Upgrading again re-runs every
  /// branch in between over a schema that may already have the change, so each
  /// branch must be idempotent (`CREATE TABLE/INDEX IF NOT EXISTS`, the
  /// `_isDuplicateColumn` guard).
  static const schemaVersion = 20;

  /// Largest number of write operations sent in one sqflite batch message.
  ///
  /// One batch is one platform-channel call: Dart encodes every operation into
  /// a UTF-8 buffer on the UI thread and Android decodes it on the main thread
  /// before the SQLite worker sees it. A full VOD catalogue (~30k items, 17
  /// columns each) sent as one batch froze the TV box for the whole encode and
  /// tripped the input-dispatch ANR, so every bulk write flushes in bounded
  /// pieces. Inside a transaction the flushes still belong to that transaction;
  /// outside one each is its own atomic batch.
  static const int _writeBatchChunk = 500;

  /// Largest the write-ahead log is allowed to stay after a checkpoint.
  ///
  /// SQLite keeps the WAL file at whatever length the last checkpoint reached
  /// unless told otherwise, and a starved checkpoint left 278 MB of it in the
  /// field. 64 MB is enough headroom for a guide write burst and small enough
  /// that the recovery scan at open is a few milliseconds. Enforced by
  /// [checkpointWal] and [_configure].
  static const int kWALSizeLimitBytes = 64 * 1024 * 1024;

  static Future<AppDatabase> open() async {
    // Desktop platforms use the FFI implementation; mobile uses the plugin.
    final DatabaseFactory factory;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      factory = databaseFactoryFfi;
    } else {
      factory = mobile_sqflite.databaseFactory;
    }

    final dir = await getApplicationSupportDirectory();
    // One-shot: the fork moved the Windows data folder from the old owner's
    // `%APPDATA%\GCHOfficial\iptvs` to `%APPDATA%\SNBogdanov\iptvs`.
    await migrateLegacyWindowsData(dir);
    final path = p.join(dir.path, 'iptv.db');
    final vault = SecretLocatorVault();
    await vault.ensureKey();
    final app = await _openWithFactory(path, factory, vault);
    if (vault.generatedNewKey) await app._migrateLegacyCacheSecrets();
    return app;
  }

  /// Opens (and migrates) the database at an explicit [path] using the FFI
  /// factory. Lets tests exercise schema creation, migrations, and the
  /// read/write methods without depending on `path_provider`.
  @visibleForTesting
  static Future<AppDatabase> openAt(
    String path, {
    DatabaseFactory? factory,
  }) async {
    sqfliteFfiInit();
    final vault = SecretLocatorVault();
    await vault.ensureKey();
    final app = await _openWithFactory(
      path,
      factory ?? databaseFactoryFfi,
      vault,
    );
    if (vault.generatedNewKey) await app._migrateLegacyCacheSecrets();
    return app;
  }

  static Future<AppDatabase> _openWithFactory(
    String path,
    DatabaseFactory factory,
    SecretLocatorVault vault,
  ) async {
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        // On Android `sqflite` keeps its native databases in a process-wide
        // static map, so when the Activity/FlutterEngine is recreated in a
        // cached process (user leaves the app and reopens it) `openDatabase`
        // returns the *same* native connection with `recoveredInTransaction`.
        // If the old Dart isolate was killed in the middle of a transaction
        // (a page read, a watch-outbox write, a background backfill), that
        // connection stays inside `BEGIN` forever and the plugin queues every
        // statement of the new isolate behind it. `main()` then never reaches
        // `runApp`, leaving a black, ANR-prone window until the process is
        // killed. `sqflite` rolls the stale transaction back on open only in
        // debug mode by default; enable it in release too.
        rollbackActiveTransactionOnOpen: true,
        onConfigure: _configure,
        onCreate: (db, _) async {
          await db.execute('''
          CREATE TABLE sources (
            id           TEXT PRIMARY KEY,
            name         TEXT NOT NULL,
            synced_at    INTEGER,
            epg_synced_at INTEGER
          )
        ''');
          await db.execute('''
          CREATE TABLE categories (
            source_id TEXT NOT NULL,
            id        TEXT NOT NULL,
            title     TEXT NOT NULL,
            PRIMARY KEY (source_id, id)
          )
        ''');
          await db.execute('''
          CREATE TABLE channels (
            source_id   TEXT NOT NULL,
            id          TEXT NOT NULL,
            name        TEXT NOT NULL,
            number      INTEGER,
            logo        TEXT,
            category_id TEXT,
            extra       TEXT,
            archive_days INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (source_id, id)
          )
        ''');
          await _createProgrammes(db);
          await _createEpgActive(db);
          await _createMediaTables(db);
          await _createFavorites(db);
          await _createPlaybackPositions(db);
          await _createWatchedMedia(db);
          await _createIgnoredMedia(db);
          await _createFavoritesOutbox(db);
          await _createWatchOutbox(db);
          await db.execute(
            'CREATE INDEX idx_channels_source ON channels(source_id)',
          );
          await db.execute(
            'CREATE INDEX idx_channels_source_cat ON channels(source_id, category_id)',
          );
        },
        onUpgrade: (db, oldV, newV) async {
          if (oldV < 2) {
            await db.execute(
              'ALTER TABLE sources ADD COLUMN epg_synced_at INTEGER',
            );
            await _createProgrammes(db);
          }
          if (oldV < 3) {
            await _createMediaTables(db);
          }
          if (oldV >= 3 && oldV < 4) {
            await _addMediaPagingColumns(db);
            await _createMediaEnrichment(db);
          }
          if (oldV < 5) {
            await _createMediaPageState(db);
          }
          if (oldV >= 3 && oldV < 6) {
            await _addMediaDisplayOrderColumn(db);
          }
          if (oldV >= 3 && oldV < 7) {
            await _addMediaHierarchyColumns(db);
            await _addMediaPageParentColumn(db);
            await _createExternalMetadata(db);
          }
          if (oldV < 8) {
            // Repair DBs created fresh at v7 (and pre-v3 upgrades): `onCreate` /
            // `_createMediaTables` built every media table except external_metadata,
            // so it was missing until now. Idempotent (CREATE TABLE IF NOT EXISTS).
            await _createExternalMetadata(db);
          }
          if (oldV < 9) {
            // User favorites. `_createFavorites` lives outside `_createMediaTables`,
            // so this repair branch covers every upgrade path (incl. pre-v3, which
            // skips the v3+ media ALTER branches). Idempotent.
            await _createFavorites(db);
          }
          if (oldV < 10) {
            // Catch-up window per channel. The `channels` table is built in
            // `onCreate` (not `_createMediaTables`), so every upgrade path lands
            // here; the ALTER is guarded against a pre-existing column.
            await _addChannelArchiveColumn(db);
          }
          if (oldV < 11) {
            // VOD resume positions. Standalone table (like `favorites`, outside
            // `_createMediaTables`), so this one repair branch covers every
            // upgrade path. Idempotent.
            await _createPlaybackPositions(db);
          }
          if (oldV < 12) {
            // `nowNext` scans by (source_id, start) with no channel_id
            // constraint, so the existing (source_id, channel_id, start) lookup
            // index doesn't serve it. `programmes` is created by
            // `_createProgrammes` (called from `onCreate` and the `oldV < 2`
            // branch), which now creates this index too — `IF NOT EXISTS` makes
            // this branch a no-op on that path and a real repair everywhere else.
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_prog_source_start '
              'ON programmes(source_id, start)',
            );
          }
          if (oldV < 13) {
            // The `nowNext` "now" query also filters on `stop`, which
            // `idx_prog_source_start` doesn't carry — so every candidate row
            // cost a table lookup just to be discarded. This covering index
            // decides the whole predicate from the index entry. Created by
            // `_createProgrammes` too, so `IF NOT EXISTS` makes this a no-op
            // on the `onCreate`/`oldV < 2` paths and a real repair elsewhere.
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_prog_now '
              'ON programmes(source_id, start, stop, channel_id)',
            );
            // The "next" query pins `INDEXED BY idx_prog_lookup` (see
            // `_nextQuery`), which is a hard dependency: without the index the
            // query fails outright. Every supported upgrade path already has
            // it; re-asserting it here costs one no-op DDL and removes the
            // failure mode entirely.
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_prog_lookup '
              'ON programmes(source_id, channel_id, start)',
            );
          }
          if (oldV < 14) {
            // Pending favorite changes awaiting a cloud push. Standalone table
            // (like `favorites` and `playback_positions`, outside
            // `_createMediaTables`), so this one branch covers every upgrade
            // path including pre-v3 — which skips the v3+ media branches
            // entirely. Idempotent.
            await _createFavoritesOutbox(db);
            // The seed below reads `favorites`, which an upgrade recorded at
            // v9+ never re-creates — and a database that never had it (an old
            // partial fixture, or any path where the v9 branch was skipped)
            // would make this branch throw and take the whole open with it.
            // `_createFavorites` is CREATE TABLE IF NOT EXISTS, so asserting it
            // here costs one no-op DDL and removes that failure mode.
            await _createFavorites(db);
            // Seed it with everything already favorited, as pending adds.
            //
            // Favorites now sync automatically, and the pull mirrors the
            // profile: it clears the cloud-managed sources and re-applies the
            // cloud's set. On the first launch after this upgrade a paired
            // device whose favorites were never pushed (the user only ever
            // pressed Pull, or favorited things since the last Push) would have
            // an empty outbox — and every one of those favorites would be
            // deleted, unprompted, by a sync the user never asked for. Before
            // this, that destruction at least required pressing Pull.
            //
            // Seeding says the true thing: these are local changes the cloud
            // has not been told about. The pull then rebases them instead of
            // erasing them, and the first push sends them up. Re-sending a
            // favorite the cloud already has is a no-op there.
            //
            // OR IGNORE, not OR REPLACE: the branch must survive being re-run
            // (there is no onDowngrade), and a re-run must not overwrite a
            // pending *removal* with an add — that would resurrect exactly what
            // the user deleted.
            await db.execute(
              '''
              INSERT OR IGNORE INTO favorites_outbox
                (source_id, kind, item_id, op, updated_at)
              SELECT source_id, kind, item_id, 'add', ?
                FROM favorites
            ''',
              [DateTime.now().millisecondsSinceEpoch],
            );
          }
          if (oldV < 15) {
            // Titles played to the end — what a finished card's full bar means.
            // Standalone table (like `favorites` and `playback_positions`,
            // outside `_createMediaTables`), so this one branch covers every
            // upgrade path including pre-v3. Idempotent.
            await _createWatchedMedia(db);
          }
          if (oldV < 16) {
            // Pending watch-state changes awaiting a cloud push (resume points
            // and watched marks). Standalone table, like the favorites outbox.
            await _createWatchOutbox(db);
            // Both source tables are created by their own (older) branches, but
            // the seeds below read them: an upgrade path that skipped those
            // branches must not turn into a failed open. `IF NOT EXISTS`, so
            // this costs one no-op DDL on every real path.
            await _createPlaybackPositions(db);
            await _createWatchedMedia(db);
            // Seed with everything already known locally.
            //
            // Without this, the first pull after the upgrade would mirror the
            // profile — which has never heard of this history — and delete every
            // resume point and watched mark of the cloud-managed sources: the
            // exact data-loss shape the favorites seed was added for. Re-sending
            // state the cloud already has is a no-op upsert there.
            //
            // OR IGNORE, not OR REPLACE: the branch must survive being re-run
            // (there is no onDowngrade), and a re-run must not overwrite a
            // pending *clear* with an in-progress state — that would resurrect
            // an entry the user removed from Continue watching.
            final now = DateTime.now().millisecondsSinceEpoch;
            await db.execute(
              '''
              INSERT OR IGNORE INTO watch_outbox
                (source_id, kind, item_id, position_ms, duration_ms, watched,
                 updated_at)
              SELECT source_id, kind, item_id, position_ms, duration_ms, 0, ?
                FROM playback_positions
            ''',
              [now],
            );
            await db.execute(
              '''
              INSERT OR IGNORE INTO watch_outbox
                (source_id, kind, item_id, position_ms, duration_ms, watched,
                 updated_at)
              SELECT source_id, kind, item_id, 0, 0, 1, ?
                FROM watched_media
            ''',
              [now],
            );
          }
          if (oldV < 17) {
            // `sort_date`: the release-date sort key, so the **paged**
            // catalogue read can order in SQL (see `MediaOrder`). `year` holds
            // the provider's own string (`2026-09-29`, `29.09.2026`, `2026`),
            // which no query can order chronologically; the key is the same
            // `releaseSortKey` the Dart comparator used, written at ingest
            // from now on, and backfilled for existing rows in bounded batches
            // by `backfillMediaSortDates` (run from `main`, unawaited: NULL
            // means "not computed yet" and sorts as an undated row until its
            // turn comes).
            //
            // Guarded on the table existing: a fixture (or damaged) database can
            // reach this branch without the media tables at all — the v7 repair
            // case in `persistence_test` is exactly that — and
            // `_createMediaTables` builds the column for a real fresh install.
            if (await _hasTable(db, 'media_items')) {
              try {
                await db.execute(
                  'ALTER TABLE media_items ADD COLUMN sort_date INTEGER',
                );
              } on DatabaseException catch (e) {
                if (!_isDuplicateColumn(e)) rethrow;
              }
            }
          }
          if (oldV < 18) {
            // **Favorites are per profile.** `profile_id` joins the primary key
            // of `favorites` and `favorites_outbox`: two profiles can hold a
            // source with the same id (a cloned profile, or the same provider
            // added to both), and with the old key a star pressed in one
            // profile reappeared in the other. The cloud half already scopes
            // favorites by profile; this is the local half.
            //
            // SQLite cannot change a primary key in place, so both tables are
            // rebuilt. Existing rows keep `profile_id = ''` and are adopted by
            // the profile in use at the first `bindFavoritesProfile`.
            await _addProfileToFavorites(db, 'favorites');
            await _addProfileToFavorites(db, 'favorites_outbox');
          }
          if (oldV < 19) {
            // Titles the user marked "ignore" after a playback error. Local
            // only, deliberately: a 404 here can be this device's proxy or
            // provider route, so it must not travel to the profile and mark the
            // title watched everywhere. Standalone like `watched_media`, so
            // this one branch covers every upgrade path.
            await _createIgnoredMedia(db);
          }
          if (oldV < 20) {
            // Staged guide replacement: rows carry a generation and reads see
            // only the active one (see `replaceEpg`/`replaceEpgStream`).
            // Existing rows default to generation 0, and a missing `epg_active`
            // row reads as generation 0, so a migrated cache stays visible
            // unchanged until its next refresh lands.
            if (await _hasTable(db, 'programmes')) {
              try {
                await db.execute(
                  'ALTER TABLE programmes ADD COLUMN generation INTEGER NOT NULL DEFAULT 0',
                );
              } on DatabaseException catch (e) {
                if (!_isDuplicateColumn(e)) rethrow;
              }
              // The old index has no `generation`, so a query filtered by it
              // would fall back to another index and lose the sorted/covering
              // plan; drop and rebuild with the new leading columns.
              await db.execute('DROP INDEX IF EXISTS idx_prog_now');
              await db.execute(
                'CREATE INDEX idx_prog_now '
                'ON programmes(source_id, generation, start, stop, channel_id)',
              );
            }
            await _createEpgActive(db);
          }
        },
      ),
    );
    return AppDatabase._(db, vault);
  }

  /// Connection tuning, applied before the version check so it also covers
  /// `onCreate`/`onUpgrade`. `sqflite_common` runs `onConfigure` *outside* the
  /// migration transaction (`database_mixin.dart`, "first configure it"),
  /// which is what makes `journal_mode` legal here — it cannot be changed
  /// inside a transaction.
  ///
  /// Only the desktop FFI backend is really being fixed: it runs raw sqlite
  /// defaults, notably a 2 MB page cache against a cache file that a
  /// 250k-channel portal drives past a gigabyte. Android's framework already
  /// enables compatibility WAL, so there the pragmas are near no-ops.
  static Future<void> _configure(Database db) async {
    // Concurrent reads during a write, and far cheaper commits. `setJournalMode`
    // exists because Android's `execSQL` rejects a value-returning pragma
    // unless WAL is declared in the manifest; it falls back to `rawQuery`.
    await db.setJournalMode('WAL');    // WAL + NORMAL is durable across an app crash; only an OS crash or power
    // loss can cost the most recent commits. This database is a rebuildable
    // provider cache plus small user state (favorites, resume positions), so
    // that trade is the same one the Android framework makes by default.
    await db.execute('PRAGMA synchronous = NORMAL');
    // 8 MB of page cache (negative = KiB) instead of sqlite's 2 MB default.
    await db.execute('PRAGMA cache_size = -8000');
    // Cap what a checkpoint may leave behind. Without it the WAL grew to
    // 278 MB in the field: a long-running app with concurrent reads starves
    // the automatic checkpoint, and every later open scans the whole file
    // before the first query. A value-returning pragma, so `rawQuery` — see
    // [checkpointWal].
    await db.rawQuery('PRAGMA journal_size_limit = $kWALSizeLimitBytes');
    // Deliberately NOT setting `temp_store = MEMORY`: `readChannels` sorts by
    // `number, name` with no index to serve it, so a 250k-channel source would
    // move an unbounded sorter into RAM on exactly the low-memory TV boxes
    // that can least afford it. Pinning the `nowNext` "next" query on
    // `idx_prog_lookup` already removed the one hot temp B-tree this would
    // have helped.
  }

  Future<void> _migrateLegacyCacheSecrets() async {
    final channelRows = await _db.query(
      'channels',
      columns: ['source_id', 'id', 'extra'],
    );
    final mediaRows = await _db.query(
      'media_items',
      columns: ['source_id', 'kind', 'id', 'extra'],
    );
    final hasEncrypted = [...channelRows, ...mediaRows].any(
      (row) =>
          (row['extra'] as String?)?.contains('"$secretLocatorKey"') ?? false,
    );
    if (hasEncrypted) {
      await _invalidateRegenerableCache();
      return;
    }
    await _db.transaction((txn) async {
      for (final row in channelRows) {
        final raw = row['extra'] as String?;
        if (raw == null) continue;
        final protectedExtra = await protectSecretLocators(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
          _vault,
        );
        await txn.update(
          'channels',
          {'extra': protectedExtra.isEmpty ? null : jsonEncode(protectedExtra)},
          where: 'source_id = ? AND id = ?',
          whereArgs: [row['source_id'], row['id']],
        );
      }
      for (final row in mediaRows) {
        final raw = row['extra'] as String?;
        if (raw == null) continue;
        final protectedExtra = await protectSecretLocators(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
          _vault,
        );
        await txn.update(
          'media_items',
          {'extra': protectedExtra.isEmpty ? null : jsonEncode(protectedExtra)},
          where: 'source_id = ? AND kind = ? AND id = ?',
          whereArgs: [row['source_id'], row['kind'], row['id']],
        );
      }
    });
  }

  Future<void> _invalidateRegenerableCache() async {
    await _db.transaction((txn) async {
      for (final table in [
        'categories',
        'channels',
        'programmes',
        'epg_active',
        'media_categories',
        'media_items',
        'media_sync',
        'media_page_state',
        'external_metadata',
      ]) {
        await txn.delete(table);
      }
      await txn.update('sources', {'synced_at': null, 'epg_synced_at': null});
    });
  }

  static Future<void> _createProgrammes(Database db) async {
    await db.execute('''
      CREATE TABLE programmes (
        source_id   TEXT NOT NULL,
        channel_id  TEXT NOT NULL,
        start       INTEGER NOT NULL,
        stop        INTEGER NOT NULL,
        title       TEXT NOT NULL,
        description TEXT,
        generation  INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_prog_lookup ON programmes(source_id, channel_id, start)',
    );
    await db.execute(
      'CREATE INDEX idx_prog_source_start ON programmes(source_id, start)',
    );
    // Covering index for the `nowNext` "now" query — see `_nowQuery`. The
    // generation sits before `start` so the active guide's slice streams without
    // touching another generation's rows (and prune/cleanup filter the same way).
    await db.execute(
      'CREATE INDEX idx_prog_now '
      'ON programmes(source_id, generation, start, stop, channel_id)',
    );
  }

  /// Which staged guide generation a source's reads see.
  ///
  /// A refresh writes its rows under a fresh generation in separate short
  /// transactions — reads keep serving the previous generation throughout —
  /// and then flips this one row, so the swap is atomic and never holds the
  /// single sqflite connection for the whole ingest. No row (a migrated cache,
  /// or a source seeded without a library) means generation 0.
  static Future<void> _createEpgActive(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS epg_active (
        source_id  TEXT PRIMARY KEY,
        generation INTEGER NOT NULL
      )
    ''');
  }

  static Future<void> _createMediaTables(Database db) async {
    await db.execute('''
      CREATE TABLE media_sync (
        source_id TEXT NOT NULL,
        kind      TEXT NOT NULL,
        synced_at INTEGER NOT NULL,
        loaded_pages INTEGER NOT NULL DEFAULT 1,
        total_pages INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (source_id, kind)
      )
    ''');
    await db.execute('''
      CREATE TABLE media_categories (
        source_id TEXT NOT NULL,
        kind      TEXT NOT NULL,
        id        TEXT NOT NULL,
        title     TEXT NOT NULL,
        PRIMARY KEY (source_id, kind, id)
      )
    ''');
    await db.execute('''
      CREATE TABLE media_items (
        source_id   TEXT NOT NULL,
        kind        TEXT NOT NULL,
        id          TEXT NOT NULL,
        title       TEXT NOT NULL,
        parent_id   TEXT,
        category_id TEXT,
        poster      TEXT,
        backdrop    TEXT,
        description TEXT,
        year        TEXT,
        rating      REAL,
        duration_seconds INTEGER,
        season_number INTEGER,
        episode_number INTEGER,
        provider_id TEXT,
        extra       TEXT,
        display_order INTEGER NOT NULL DEFAULT 0,
        sort_date   INTEGER,
        PRIMARY KEY (source_id, kind, id)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_media_items_source_kind ON media_items(source_id, kind)',
    );
    await db.execute(
      'CREATE INDEX idx_media_items_source_kind_cat ON media_items(source_id, kind, category_id)',
    );
    await _createMediaEnrichment(db);
    await _createMediaPageState(db);
    await _createExternalMetadata(db);
  }

  static Future<void> _addMediaPagingColumns(Database db) async {
    await db.execute(
      'ALTER TABLE media_sync ADD COLUMN loaded_pages INTEGER NOT NULL DEFAULT 1',
    );
    await db.execute(
      'ALTER TABLE media_sync ADD COLUMN total_pages INTEGER NOT NULL DEFAULT 1',
    );
  }

  static Future<void> _createMediaEnrichment(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS media_enrichment (
        source_id     TEXT NOT NULL,
        kind          TEXT NOT NULL,
        media_id      TEXT NOT NULL,
        provider      TEXT NOT NULL,
        provider_id   TEXT,
        title         TEXT,
        overview      TEXT,
        poster        TEXT,
        backdrop      TEXT,
        year          TEXT,
        rating        REAL,
        payload       TEXT,
        refreshed_at  INTEGER NOT NULL,
        PRIMARY KEY (source_id, kind, media_id, provider)
      )
    ''');
  }

  static Future<void> _createMediaPageState(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS media_page_state (
        source_id   TEXT NOT NULL,
        kind        TEXT NOT NULL,
        parent_id   TEXT NOT NULL DEFAULT '',
        category_id TEXT NOT NULL DEFAULT '',
        synced_at   INTEGER NOT NULL,
        loaded_pages INTEGER NOT NULL DEFAULT 1,
        total_pages INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (source_id, kind, parent_id, category_id)
      )
    ''');
  }

  static Future<void> _addMediaDisplayOrderColumn(Database db) async {
    await db.execute(
      'ALTER TABLE media_items ADD COLUMN display_order INTEGER NOT NULL DEFAULT 0',
    );
  }

  static Future<void> _addMediaHierarchyColumns(Database db) async {
    Future<void> add(String sql) async {
      try {
        await db.execute(sql);
      } on DatabaseException catch (e) {
        if (!_isDuplicateColumn(e)) rethrow;
      }
    }

    await add('ALTER TABLE media_items ADD COLUMN parent_id TEXT');
    await add('ALTER TABLE media_items ADD COLUMN backdrop TEXT');
    await add('ALTER TABLE media_items ADD COLUMN rating REAL');
    await add('ALTER TABLE media_items ADD COLUMN duration_seconds INTEGER');
    await add('ALTER TABLE media_items ADD COLUMN season_number INTEGER');
    await add('ALTER TABLE media_items ADD COLUMN episode_number INTEGER');
    await add('ALTER TABLE media_items ADD COLUMN provider_id TEXT');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_media_items_parent ON media_items(source_id, kind, parent_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_media_items_provider ON media_items(source_id, kind, provider_id)',
    );
  }

  static Future<void> _addMediaPageParentColumn(Database db) async {
    try {
      await db.execute(
        'ALTER TABLE media_page_state ADD COLUMN parent_id TEXT NOT NULL DEFAULT ""',
      );
    } on DatabaseException catch (e) {
      if (!_isDuplicateColumn(e)) rethrow;
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS media_page_state_v7 (
        source_id   TEXT NOT NULL,
        kind        TEXT NOT NULL,
        parent_id   TEXT NOT NULL DEFAULT '',
        category_id TEXT NOT NULL DEFAULT '',
        synced_at   INTEGER NOT NULL,
        loaded_pages INTEGER NOT NULL DEFAULT 1,
        total_pages INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (source_id, kind, parent_id, category_id)
      )
    ''');
    await db.execute('''
      INSERT OR REPLACE INTO media_page_state_v7
      (source_id, kind, parent_id, category_id, synced_at, loaded_pages, total_pages)
      SELECT source_id, kind, COALESCE(parent_id, ''), category_id,
             synced_at, loaded_pages, total_pages
      FROM media_page_state
    ''');
    await db.execute('DROP TABLE media_page_state');
    await db.execute(
      'ALTER TABLE media_page_state_v7 RENAME TO media_page_state',
    );
  }

  static Future<void> _addChannelArchiveColumn(Database db) async {
    try {
      await db.execute(
        'ALTER TABLE channels ADD COLUMN archive_days INTEGER NOT NULL DEFAULT 0',
      );
    } on DatabaseException catch (e) {
      if (!_isDuplicateColumn(e)) rethrow;
    }
  }

  /// Whether [table] exists. Used by migration branches that must not fail on a
  /// database whose older tables were never created (a fixture, a damaged file,
  /// an upgrade path from before the table existed).
  static Future<bool> _hasTable(Database db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    return rows.isNotEmpty;
  }

  static bool _isDuplicateColumn(DatabaseException e) {
    final message = e.toString().toLowerCase();
    return message.contains('duplicate column') ||
        message.contains('duplicate column name');
  }

  /// Whether [table] has a column named [column].
  static Future<bool> _hasColumn(
    Database db,
    String table,
    String column,
  ) async {
    final info = await db.rawQuery('PRAGMA table_info("$table")');
    return info.any((row) => row['name'] == column);
  }

  /// Adds `profile_id` to the primary key of a favorites table.
  ///
  /// SQLite cannot alter a primary key, so the table is rebuilt: legacy rows
  /// keep `profile_id = ''` (the column default) and are adopted by the first
  /// profile that binds — see [bindFavoritesProfile]. The owning index has to be
  /// dropped first: index names are global, and the rename would otherwise keep
  /// `idx_favorites_source_kind` attached to the renamed table, making the
  /// `CREATE INDEX IF NOT EXISTS` a no-op and dropping the index with it.
  ///
  /// Re-entrant: a database that already has the column (a downgrade re-stamped
  /// the version, or `onCreate` built the new shape) is left alone, and a table
  /// that was never created is created fresh.
  static Future<void> _addProfileToFavorites(Database db, String table) async {
    if (!await _hasTable(db, table)) {
      if (table == 'favorites') {
        await _createFavorites(db);
      } else {
        await _createFavoritesOutbox(db);
      }
      return;
    }
    if (await _hasColumn(db, table, 'profile_id')) return;

    final legacy = '${table}_pre_profile';
    await db.execute('DROP INDEX IF EXISTS idx_favorites_source_kind');
    await db.execute('ALTER TABLE $table RENAME TO $legacy');
    if (table == 'favorites') {
      await _createFavorites(db);
      await db.execute('''
        INSERT OR REPLACE INTO favorites
          (profile_id, source_id, kind, item_id, created_at)
        SELECT '', source_id, kind, item_id, created_at FROM $legacy
      ''');
    } else {
      await _createFavoritesOutbox(db);
      await db.execute('''
        INSERT OR REPLACE INTO favorites_outbox
          (profile_id, source_id, kind, item_id, op, updated_at)
        SELECT '', source_id, kind, item_id, op, updated_at FROM $legacy
      ''');
    }
    await db.execute('DROP TABLE $legacy');
  }

  static Future<void> _createExternalMetadata(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS external_metadata (
        source_id    TEXT NOT NULL,
        media_kind   TEXT NOT NULL,
        media_id     TEXT NOT NULL,
        provider     TEXT NOT NULL,
        provider_key TEXT NOT NULL,
        title        TEXT,
        overview     TEXT,
        poster       TEXT,
        backdrop     TEXT,
        year         TEXT,
        rating       REAL,
        payload      TEXT,
        refreshed_at INTEGER NOT NULL,
        PRIMARY KEY (source_id, media_kind, media_id, provider)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_external_metadata_provider ON external_metadata(provider, provider_key)',
    );
  }

  static Future<void> _createFavorites(Database db) async {
    // Favorited live channels / movies / series, keyed by their source-stable
    // ids **and the profile** they were starred in.
    //
    // The profile belongs in the key: two profiles can hold a source with the
    // same id (a cloned profile, or a device where the same provider was added
    // to both), and with the key being `(source_id, kind, item_id)` a star
    // pressed in one profile reappeared in the other (reported). The cloud model
    // already scopes favorites by profile, so this is the local half of the same
    // rule.
    //
    // Deliberately separate from `channels` / `media_items` so a library
    // refresh (which replaces those rows) never drops a user's favorites.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS favorites (
        profile_id TEXT NOT NULL DEFAULT '',
        source_id  TEXT NOT NULL,
        kind       TEXT NOT NULL,
        item_id    TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (profile_id, source_id, kind, item_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_favorites_source_kind ON favorites(source_id, kind)',
    );
  }

  /// Favorite changes made locally that the cloud hasn't been told about yet.
  ///
  /// The cloud merge is a *delta* — devices push what changed, not the whole
  /// set, so two devices editing different favorites can't clobber each other
  /// (`push_favorites_delta`). Computing that delta needs local change
  /// tracking: a favorite present in the cloud but absent locally is either
  /// "deleted here" or "added there and not pulled yet", and nothing in
  /// `favorites` alone can tell those apart.
  ///
  /// An outbox rather than a snapshot of the last push: it is bounded by what
  /// the user actually toggled, not by the size of the library (tens of
  /// thousands of favorites on a large portal).
  ///
  /// `op` is `'add'` or `'remove'`, and the key is the favorite's identity, so
  /// toggling the same item repeatedly collapses to its latest state instead of
  /// queueing a row per press.
  static Future<void> _createFavoritesOutbox(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS favorites_outbox (
        profile_id TEXT NOT NULL DEFAULT '',
        source_id  TEXT NOT NULL,
        kind       TEXT NOT NULL,
        item_id    TEXT NOT NULL,
        op         TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (profile_id, source_id, kind, item_id)
      )
    ''');
  }

  /// Pending watch-state changes awaiting a cloud push.
  ///
  /// Keyed like [recordFavoriteChange]'s outbox — one row per title — so a
  /// 30-second position tick replaces the previous row instead of queueing a
  /// history of them. A row's `watched` flag and its position are kept together
  /// because they are mutually exclusive states of the same title: `watched`
  /// true (finished), `position_ms > 0` (in progress), or neither (the entry was
  /// cleared — a removal the cloud has to hear about).
  static Future<void> _createWatchOutbox(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS watch_outbox (
        source_id   TEXT NOT NULL,
        kind        TEXT NOT NULL,
        item_id     TEXT NOT NULL,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        watched     INTEGER NOT NULL DEFAULT 0,
        updated_at  INTEGER NOT NULL,
        PRIMARY KEY (source_id, kind, item_id)
      )
    ''');
  }

  static Future<void> _createPlaybackPositions(Database db) async {
    // VOD resume positions (movies/episodes), keyed like `favorites` by the
    // source-stable ids and deliberately separate from `media_items` so a
    // library refresh never drops them. Rows are removed when playback
    // finishes (>~95%) or the media is deleted upstream.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS playback_positions (
        source_id   TEXT NOT NULL,
        kind        TEXT NOT NULL,
        item_id     TEXT NOT NULL,
        position_ms INTEGER NOT NULL,
        duration_ms INTEGER NOT NULL,
        updated_at  INTEGER NOT NULL,
        PRIMARY KEY (source_id, kind, item_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_positions_source_updated '
      'ON playback_positions(source_id, updated_at)',
    );
  }

  static Future<void> _createWatchedMedia(Database db) async {
    // Titles a user has played to the end (past `kFinishedFraction`) — the
    // *terminal* "seen it" fact behind a finished card's full progress bar.
    // Deliberately a separate table, not a flag on `playback_positions`: that
    // table's rows are unfinished by construction (sessions upsert one and a
    // completion deletes it), while "watched once" is a fact about the title
    // that survives until a *new* session reopens it. Keyed like `favorites`
    // and `playback_positions` by the source-stable ids, so a library refresh
    // can never drop the marks. `updated_at` is when it was finished.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS watched_media (
        source_id  TEXT NOT NULL,
        kind       TEXT NOT NULL,
        item_id    TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (source_id, kind, item_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_watched_source_kind '
      'ON watched_media(source_id, kind)',
    );
  }

  /// Titles the user explicitly chose to ignore after a playback error.
  ///
  /// **Local only and deliberately not synced.** A failed open is usually this
  /// device's route to the provider (proxy, DNS, a 404 from one edge), so
  /// pushing it to the profile would mark the title watched on every other
  /// device — exactly the "video played that I never saw" shape the watch
  /// outbox exists to avoid. Locally it is treated like a finished title for
  /// *ordering* purposes: the card draws as done, "unwatched" filters skip it,
  /// and auto-advance/Next step over it (see `next_video_action`). A successful
  /// playback clears the mark again ([savePlaybackPosition]).
  static Future<void> _createIgnoredMedia(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ignored_media (
        source_id  TEXT NOT NULL,
        kind       TEXT NOT NULL,
        item_id    TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (source_id, kind, item_id)
      )
    ''');
  }

  /// Atomically moves every cache and user-state row from the pre-PR4
  /// credential-derived namespace to the stable [SourceConfig.id] namespace.
  ///
  /// **Collision-safe, because the destination is not guaranteed empty.** The
  /// same provider can exist under a credential-derived legacy key *and* under a
  /// stable id — a re-added source, or an earlier run that migrated some tables
  /// and not others — leaving both namespaces holding the same category,
  /// channel and EPG ids. The plain `UPDATE ... SET source_id` had nowhere to
  /// put the duplicate and violated the table's `(source_id, id)` primary key,
  /// and since this runs from `main()` *before* `runApp` the exception aborted
  /// startup outright: no first frame, so no window and no error on screen at
  /// all. The rule now is that the **stable namespace wins**: a legacy row whose
  /// key already exists under [toSourceId] is dropped (it duplicates a row that
  /// is already in use), and every legacy row that does not collide is still
  /// moved. The whole move stays one transaction, so a failure anywhere rolls
  /// back to the pre-migration state.
  Future<void> migrateSourceNamespace(
    String fromSourceId,
    String toSourceId,
  ) async {
    if (fromSourceId == toSourceId) return;
    await _db.transaction((txn) async {
      for (final table in const [
        'categories',
        'channels',
        'programmes',
        'epg_active',
        'media_sync',
        'media_categories',
        'media_items',
        'media_enrichment',
        'media_page_state',
        'external_metadata',
        'favorites',
        // Pending favorite changes awaiting a cloud push. It was left out of
        // this list, so a source whose id was migrated kept its outbox under the
        // dead legacy id — and the delta push reads exactly this table, so it
        // would have sent favorites for a source the profile no longer has.
        'favorites_outbox',
        'playback_positions',
        'watched_media',
        // Titles the user marked "ignore" after a playback error: keyed by the
        // source, and a migrated source must keep that memory.
        'ignored_media',
        // Pending watch-state changes, for exactly the same reason as the
        // favorites outbox above: they are keyed by source, and the delta push
        // reads this table.
        'watch_outbox',
      ]) {
        final keys = await _keyColumnsOtherThanSource(txn, table);
        if (keys.isNotEmpty) {
          final match = keys.map((k) => 'd."$k" = "$table"."$k"').join(' AND ');
          await txn.rawDelete(
            'DELETE FROM "$table" WHERE source_id = ? AND EXISTS ('
            'SELECT 1 FROM "$table" AS d WHERE d.source_id = ? AND $match)',
            [fromSourceId, toSourceId],
          );
        }
        await txn.update(
          table,
          {'source_id': toSourceId},
          where: 'source_id = ?',
          whereArgs: [fromSourceId],
        );
      }
      // `sources.id` is itself the primary key, so the same rule applies one
      // level up: keep the stable row, drop the legacy duplicate instead of
      // colliding on it.
      final targetExists = (await txn.query(
        'sources',
        columns: const ['id'],
        where: 'id = ?',
        whereArgs: [toSourceId],
        limit: 1,
      )).isNotEmpty;
      if (targetExists) {
        await txn.delete('sources', where: 'id = ?', whereArgs: [fromSourceId]);
      } else {
        await txn.update(
          'sources',
          {'id': toSourceId},
          where: 'id = ?',
          whereArgs: [fromSourceId],
        );
      }
    });
  }

  /// The primary-key columns of [table] other than `source_id`, in key order,
  /// or an empty list when `source_id` is not part of the key.
  ///
  /// Read from the schema rather than hardcoded: the keys differ per table
  /// (`(source_id, id)`, `(source_id, kind, item_id)`, `(source_id, kind,
  /// parent_id, category_id)`, …), and a hardcoded key that drifts from the
  /// schema would silently stop protecting the one path that must not throw. An
  /// empty result means writing `source_id` cannot collide at all — `programmes`
  /// has no primary key — so the caller skips the delete entirely.
  Future<List<String>> _keyColumnsOtherThanSource(
    DatabaseExecutor txn,
    String table,
  ) async {
    final info = await txn.rawQuery('PRAGMA table_info("$table")');
    final pk = <Map<String, Object?>>[
      for (final row in info)
        if (((row['pk'] as int?) ?? 0) > 0) row,
    ]..sort((a, b) => (a['pk'] as int).compareTo(b['pk'] as int));
    if (!pk.any((row) => row['name'] == 'source_id')) return const [];
    return [
      for (final row in pk)
        if (row['name'] != 'source_id') row['name'] as String,
    ];
  }

  /// Rewrites legacy raw-URL M3U channel keys to opaque normalized hashes while
  /// preserving cached channels, EPG references, and live favorites in one
  /// transaction. Equivalent locators intentionally collapse to one channel;
  /// their EPG rows and favorite state are retained under the shared identity.
  ///
  /// Runs on every boot for every M3U source (from `migrateAllSourceIdentities`
  /// before first paint, and again from `HomeShell`), so the already-migrated
  /// case — which is every case after the first — has to be cheap. The probes
  /// below settle it with three indexed `LIMIT 1` lookups instead of reading
  /// the whole `channels` table and scanning `favorites` and `programmes`.
  /// True when any `channels`, `favorites`, or `programmes` row for [sourceId]
  /// still carries a pre-migration (raw locator) M3U key.
  ///
  /// Each probe is an existence check the covering index can answer on its own:
  /// `channels` and `favorites` both have a composite primary key whose
  /// auto-index carries the id column, and `programmes` has
  /// `idx_prog_lookup(source_id, channel_id, start)`. So the already-migrated
  /// case never touches a table row — where the migration body below would
  /// otherwise read every channel's `extra` blob and JSON-decode it.
  ///
  /// The `channels` probe uses `GLOB` rather than `LIKE` because `LIKE` is
  /// ASCII-case-insensitive in SQLite while `isStableM3uChannelId` is a
  /// case-sensitive `startsWith`; `GLOB` matches the Dart predicate exactly.
  /// The other two mirror the `NOT LIKE` predicates the body itself uses, so
  /// probe and body can never disagree about which rows need work.
  Future<bool> _hasLegacyM3uIds(String sourceId) async {
    Future<bool> any(String sql, List<Object?> args) async =>
        (await _db.rawQuery(sql, args)).isNotEmpty;

    return await any(
          'SELECT 1 FROM channels WHERE source_id = ? '
          "AND id NOT GLOB 'm3u-channel:*' LIMIT 1",
          [sourceId],
        ) ||
        await any(
          'SELECT 1 FROM favorites WHERE source_id = ? AND kind = ? '
          "AND item_id NOT LIKE 'm3u-channel:%' LIMIT 1",
          [sourceId, ContentKind.live.name],
        ) ||
        await any(
          'SELECT 1 FROM programmes WHERE source_id = ? '
          "AND channel_id NOT LIKE 'm3u-channel:%' LIMIT 1",
          [sourceId],
        );
  }

  Future<void> migrateM3uChannelIds(String sourceId) async {
    if (!await _hasLegacyM3uIds(sourceId)) return;
    await _db.transaction((txn) async {
      final mappings = <String, String>{};
      final channelRows = await txn.query(
        'channels',
        columns: ['id', 'extra'],
        where: 'source_id = ?',
        whereArgs: [sourceId],
      );
      for (final row in channelRows) {
        final oldId = row['id'] as String;
        if (isStableM3uChannelId(oldId)) continue;
        final extra = row['extra'] as String?;
        final decoded = extra == null
            ? const <String, dynamic>{}
            : Map<String, dynamic>.from(jsonDecode(extra) as Map);
        final locator = decoded['url']?.toString() ?? oldId;
        mappings[oldId] = stableM3uChannelId(locator);
      }

      // Favorites/EPG can outlive a replaced channel cache. Their legacy M3U
      // keys were the raw locator itself, so migrate any remaining references.
      final favoriteRows = await txn.query(
        'favorites',
        columns: ['item_id'],
        where: 'source_id = ? AND kind = ? AND item_id NOT LIKE ?',
        whereArgs: [sourceId, ContentKind.live.name, 'm3u-channel:%'],
      );
      for (final row in favoriteRows) {
        final oldId = row['item_id'] as String;
        mappings.putIfAbsent(oldId, () => stableM3uChannelId(oldId));
      }
      final programmeRows = await txn.rawQuery(
        'SELECT DISTINCT channel_id FROM programmes '
        'WHERE source_id = ? AND channel_id NOT LIKE ?',
        [sourceId, 'm3u-channel:%'],
      );
      for (final row in programmeRows) {
        final oldId = row['channel_id'] as String;
        mappings.putIfAbsent(oldId, () => stableM3uChannelId(oldId));
      }

      for (final entry in mappings.entries) {
        final oldId = entry.key;
        final newId = entry.value;
        if (oldId == newId) continue;
        await txn.rawInsert(
          'INSERT OR IGNORE INTO channels '
          '(source_id, id, name, number, logo, category_id, extra, archive_days) '
          'SELECT source_id, ?, name, number, logo, category_id, extra, archive_days '
          'FROM channels WHERE source_id = ? AND id = ?',
          [newId, sourceId, oldId],
        );
        await txn.delete(
          'channels',
          where: 'source_id = ? AND id = ?',
          whereArgs: [sourceId, oldId],
        );
        await txn.update(
          'programmes',
          {'channel_id': newId},
          where: 'source_id = ? AND channel_id = ?',
          whereArgs: [sourceId, oldId],
        );
        await txn.rawInsert(
          'INSERT OR IGNORE INTO favorites (source_id, kind, item_id, created_at) '
          'SELECT source_id, kind, ?, created_at FROM favorites '
          'WHERE source_id = ? AND kind = ? AND item_id = ?',
          [newId, sourceId, ContentKind.live.name, oldId],
        );
        await txn.delete(
          'favorites',
          where: 'source_id = ? AND kind = ? AND item_id = ?',
          whereArgs: [sourceId, ContentKind.live.name, oldId],
        );
      }
    });
  }

  // ── playback positions (VOD resume) ───────────────────────────────────────

  /// Upsert the resume position for an item.
  ///
  /// Three outcomes, total:
  /// - past [kFinishedFraction] of the duration: the title is **watched** — the
  ///   position row is dropped (finished titles leave "Continue watching") and
  ///   the title is recorded in `watched_media`, the far side of the full bar
  ///   a finished card draws;
  /// - at least ten seconds in, under the threshold: a normal in-progress row,
  ///   and any `watched_media` mark is **cleared** — the user is watching the
  ///   title again, so it is not done, it is in progress (the last state a card
  ///   shows is the current state);
  /// - under ten seconds: a no-op that leaves **both** tables untouched — a
  ///   stray write after a sub-10 s reopen must not un-watch a finished film.
  static const kFinishedFraction = 0.95;

  Future<void> savePlaybackPosition(
    String sourceId,
    ContentKind kind,
    String itemId, {
    required Duration position,
    required Duration duration,
    bool completed = false,
  }) async {
    if (completed ||
        (duration > Duration.zero &&
            position.inMilliseconds >=
                duration.inMilliseconds * kFinishedFraction)) {
      await markWatched(sourceId, kind, itemId, queue: false);
      await clearPlaybackPosition(sourceId, kind, itemId, queue: false);
      // It played to the end, so an earlier "ignore after an error" no longer
      // describes it.
      await clearMediaIgnored(sourceId, kind, itemId);
      // One outbox row for the whole transition, written last: the outbox is a
      // record of committed intent, so nothing is queued for a write that
      // threw. `watched` true and no position is the terminal state.
      await _queueWatchState(
        WatchState(
          sourceId: sourceId,
          kind: kind,
          itemId: itemId,
          watched: true,
        ),
      );
      return;
    }
    // Ignore the first instants — a resume row for second 0 is just noise. This
    // early-return is deliberate before the in-progress write: it also guards
    // the watched mark from being cleared by a sub-10 s session.
    if (position < const Duration(seconds: 10)) return;
    await clearWatched(sourceId, kind, itemId, queue: false);
    // A real playback session clears an earlier ignore: the title is playable
    // again, so it must not stay hidden from the unwatched lists.
    await clearMediaIgnored(sourceId, kind, itemId);
    await _db.insert('playback_positions', {
      'source_id': sourceId,
      'kind': kind.name,
      'item_id': itemId,
      'position_ms': position.inMilliseconds,
      'duration_ms': duration.inMilliseconds,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _queueWatchState(
      WatchState(
        sourceId: sourceId,
        kind: kind,
        itemId: itemId,
        positionMs: position.inMilliseconds,
        durationMs: duration.inMilliseconds,
      ),
    );
  }

  /// Records a run-length the player **actually saw** by playing [itemId], so
  /// the catalogue card can show it afterwards. An M3U file row starts without
  /// one when the playlist omitted `#EXTINF`, and only playback knows.
  ///
  /// The real play is ground truth, so it overwrites whatever was stored —
  /// including a provider-claimed runtime a refresh may have re-seeded; a
  /// non-positive value is never written. A row replaced meanwhile simply
  /// matches nothing and the update no-ops.
  Future<void> updateLearnedMediaDuration(
    String sourceId,
    ContentKind kind,
    String itemId,
    Duration duration,
  ) async {
    final seconds = duration.inSeconds;
    if (seconds <= 0) return;
    await _db.update(
      'media_items',
      {'duration_seconds': seconds},
      where: 'source_id = ? AND kind = ? AND id = ?',
      whereArgs: [sourceId, kind.name, itemId],
    );
  }

  Future<PlaybackPosition?> readPlaybackPosition(
    String sourceId,
    ContentKind kind,
    String itemId,
  ) async {
    final rows = await _db.query(
      'playback_positions',
      where: 'source_id = ? AND kind = ? AND item_id = ?',
      whereArgs: [sourceId, kind.name, itemId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _rowToPlaybackPosition(rows.first);
  }

  Future<void> clearPlaybackPosition(
    String sourceId,
    ContentKind kind,
    String itemId, {
    bool queue = true,
  }) async {
    await _db.delete(
      'playback_positions',
      where: 'source_id = ? AND kind = ? AND item_id = ?',
      whereArgs: [sourceId, kind.name, itemId],
    );
    if (queue) {
      await _queueWatchState(
        WatchState(sourceId: sourceId, kind: kind, itemId: itemId),
      );
    }
  }

  /// Records that [itemId] has been played to the end (see `watched_media`).
  /// Idempotent: re-finishing an already-watched title just refreshes its stamp.
  /// Written by [savePlaybackPosition]'s completion branch — treat that method
  /// as the only writer, exactly like `playback_positions` rows.
  ///
  /// [queue] is the internal seam: the caller that performs a *compound* change
  /// passes false and queues the resulting state once itself.
  Future<void> markWatched(
    String sourceId,
    ContentKind kind,
    String itemId, {
    DateTime? at,
    bool queue = true,
  }) async {
    await _db.insert('watched_media', {
      'source_id': sourceId,
      'kind': kind.name,
      'item_id': itemId,
      'updated_at': (at ?? DateTime.now()).millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (queue) {
      await _queueWatchState(
        WatchState(
          sourceId: sourceId,
          kind: kind,
          itemId: itemId,
          watched: true,
        ),
      );
    }
  }

  /// Removes a title's watched mark (a new in-progress session starts).
  Future<void> clearWatched(
    String sourceId,
    ContentKind kind,
    String itemId, {
    bool queue = true,
  }) async {
    await _db.delete(
      'watched_media',
      where: 'source_id = ? AND kind = ? AND item_id = ?',
      whereArgs: [sourceId, kind.name, itemId],
    );
    // A watched mark removed on its own means the title now has no state at
    // all. [savePlaybackPosition] passes false here and queues the position it
    // writes instead — one row per title, carrying the final state.
    if (queue) {
      await _queueWatchState(
        WatchState(sourceId: sourceId, kind: kind, itemId: itemId),
      );
    }
  }

  /// The item ids of [kind] finished for [sourceId] — the titles whose cards
  /// draw a full bar. Projected to ids only, like [readPlaybackProgress]:
  /// nothing that could touch the sealed-locator path.
  Future<Set<String>> readWatchedIds(String sourceId, ContentKind kind) async {
    final rows = await _db.query(
      'watched_media',
      columns: ['item_id'],
      where: 'source_id = ? AND kind = ?',
      whereArgs: [sourceId, kind.name],
    );
    return {for (final row in rows) row['item_id'] as String};
  }

  /// The item ids the user marked **ignore** after a playback error.
  ///
  /// Deliberately separate from [readWatchedIds]: "watched" means played to the
  /// end, and a title that never opened is not that. Callers that need the
  /// "already dealt with" set for ordering — the player's skip rule, the card's
  /// progress map — union the two explicitly, so a future feature can tell the
  /// two facts apart without a schema change.
  ///
  /// Local only: see [_createIgnoredMedia] for why it is not cloud-synced.
  Future<Set<String>> readIgnoredIds(String sourceId, ContentKind kind) async {
    final rows = await _db.query(
      'ignored_media',
      columns: ['item_id'],
      where: 'source_id = ? AND kind = ?',
      whereArgs: [sourceId, kind.name],
    );
    return {for (final row in rows) row['item_id'] as String};
  }

  /// Remembers that [itemId] could not be played, so it stops being offered as
  /// "next" and leaves the unwatched lists. Idempotent.
  Future<void> markMediaIgnored(
    String sourceId,
    ContentKind kind,
    String itemId, {
    DateTime? at,
  }) async {
    await _db.insert('ignored_media', {
      'source_id': sourceId,
      'kind': kind.name,
      'item_id': itemId,
      'updated_at': (at ?? DateTime.now()).millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Drops an ignore mark — the title played successfully, so it is ordinary
  /// again.
  Future<void> clearMediaIgnored(
    String sourceId,
    ContentKind kind,
    String itemId,
  ) async {
    await _db.delete(
      'ignored_media',
      where: 'source_id = ? AND kind = ? AND item_id = ?',
      whereArgs: [sourceId, kind.name, itemId],
    );
  }

  /// Most recently watched in-progress items for [sourceId], newest first —
  /// the data behind the "Continue watching" rail.
  Future<List<PlaybackPosition>> readRecentPositions(
    String sourceId, {
    int limit = 20,
  }) async {
    final rows = await _db.query(
      'playback_positions',
      where: 'source_id = ?',
      whereArgs: [sourceId],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(_rowToPlaybackPosition).toList();
  }

  /// Watched fraction (0..1) per in-progress item of [kind] for [sourceId] —
  /// the data behind the progress bar drawn on a poster card.
  ///
  /// **Deliberately not [readRecentPositions].** The rail wants the newest 20
  /// rows; a card wants *every* row this source holds, because the title in the
  /// middle of the grid is exactly the one that needs a bar. So: a separate
  /// projected query, no row limit, no `MediaItem` built and no locator
  /// decrypted — two numbers per row, and nothing that could touch the sealed
  /// locator path.
  ///
  /// **Every row in this table is unfinished by construction** —
  /// [savePlaybackPosition] deletes at [kFinishedFraction] and ignores anything
  /// under ten seconds — so the map never carries a ~100% bar, and a card whose
  /// progress has finished simply has no entry *here*. The finished card's bar
  /// comes from a different source: `watched_media` (see [markWatched] and
  /// [readWatchedIds]) is read alongside and painted as a full bar, so "done" is
  /// a full bar while the partial fractions this method returns stay partial.
  ///
  /// A row whose duration is unusable contributes **nothing**, rather than a
  /// `0.0`: a zero-width bar draws nothing, so keeping the row would only make
  /// every card pay a [Stack] child for an invisible sliver. That matches
  /// [PlaybackPosition.progress], which also answers 0 for an unknown duration —
  /// the difference is that here the bar is simply absent instead of drawn
  /// empty.
  ///
  /// The `MIN(1.0, …)` (and the re-clamp below) is **defence against a state the
  /// API cannot produce**: [savePlaybackPosition] deletes a row at
  /// [kFinishedFraction], so every stored ratio is under 0.95. It stays because
  /// the failure it prevents is visible — a bar drawn past the poster's edge —
  /// and this method reads a table rather than trusting a writer's arithmetic.
  Future<Map<String, double>> readPlaybackProgress(
    String sourceId,
    ContentKind kind,
  ) async {
    final rows = await _db.rawQuery(
      'SELECT item_id, '
      '       MIN(1.0, position_ms * 1.0 / duration_ms) AS progress '
      'FROM playback_positions '
      'WHERE source_id = ? AND kind = ? AND duration_ms > 0',
      [sourceId, kind.name],
    );
    final out = <String, double>{};
    for (final row in rows) {
      final progress = row['progress'];
      if (progress is! num) continue;
      out[row['item_id'] as String] = progress.toDouble().clamp(0.0, 1.0);
    }
    return out;
  }

  static PlaybackPosition _rowToPlaybackPosition(Map<String, Object?> r) =>
      PlaybackPosition(
        kind: ContentKind.values.byName(r['kind'] as String),
        itemId: r['item_id'] as String,
        position: Duration(milliseconds: r['position_ms'] as int),
        duration: Duration(milliseconds: r['duration_ms'] as int),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(r['updated_at'] as int),
      );

  // ── favorites ─────────────────────────────────────────────────────────────

  /// The profile every favorites read/write without an explicit `profileId`
  /// is scoped to.
  ///
  /// Favorites are per profile **and** per source: the tables' key is
  /// `(profile_id, source_id, kind, item_id)`. Without the profile half, two
  /// profiles holding a source with the same id (a cloned profile, or the same
  /// provider added to both) shared one set of stars — pressing a star in one
  /// profile made it appear in the other, which is how a locked profile leaked
  /// another profile's favorites. The cloud already scopes favorites by
  /// profile; this is the local half of the same rule.
  ///
  /// Kept as state on the database rather than an argument on every call: the
  /// star, the player, the guide and the cross-source list all act on "the
  /// profile in use", and threading an id through each of them is how one of
  /// them ends up forgetting it. Calls that act on a *named* profile instead
  /// of the active one (the cloud pull/push) pass `profileId:` explicitly.
  ///
  /// [kOwnerlessFavoritesProfile] means "no profile" — before the first
  /// binding and on a device whose profile was removed. Rows written there are
  /// adopted by the first profile that binds (see [bindFavoritesProfile]).
  String get favoritesProfileId => _favoritesProfileId;
  String _favoritesProfileId = kOwnerlessFavoritesProfile;

  /// Points the favorites tables at [profileId] (null, empty or an ownerless
  /// key means [kOwnerlessFavoritesProfile]).
  ///
  /// Returns whether the bound profile changed — the caller uses that to force
  /// the catalogue to reload, since every in-memory favorites set belongs to
  /// the profile that was just left.
  ///
  /// On the first binding to a real profile, rows left by a build that didn't
  /// scope favorites by profile (`profile_id = ''`) are adopted by it, so an
  /// upgrade does not look like every star was cleared. Later bindings find
  /// nothing to adopt: only an ownerless device writes that key.
  Future<bool> bindFavoritesProfile(String? profileId) async {
    final next = _normalizeFavoritesProfile(profileId);
    final previous = _favoritesProfileId;
    _favoritesProfileId = next;
    if (next == kOwnerlessFavoritesProfile || next == previous) {
      return next != previous;
    }
    // `UPDATE OR REPLACE`: adopting a legacy row onto a key the profile
    // already has (a downgrade writes the ownerless key again) replaces it
    // instead of failing on the composite primary key.
    await _db.transaction((txn) async {
      await txn.rawUpdate(
        "UPDATE OR REPLACE favorites SET profile_id = ? WHERE profile_id = ''",
        [next],
      );
      await txn.rawUpdate(
        'UPDATE OR REPLACE favorites_outbox SET profile_id = ? '
        "WHERE profile_id = ''",
        [next],
      );
    });
    return true;
  }

  static String _normalizeFavoritesProfile(String? profileId) {
    if (profileId == null) return kOwnerlessFavoritesProfile;
    final trimmed = profileId.trim();
    if (trimmed.isEmpty || trimmed == kNoProfileFavoritesKey) {
      return kOwnerlessFavoritesProfile;
    }
    return trimmed;
  }

  /// The set of favorited item ids for [sourceId] / [kind] in [profileId]
  /// (default: the bound profile).
  Future<Set<String>> readFavoriteIds(
    String sourceId,
    ContentKind kind, {
    String? profileId,
  }) async {
    final profile = _favoriteProfileOrBound(profileId);
    final rows = await _db.query(
      'favorites',
      columns: ['item_id'],
      where: 'profile_id = ? AND source_id = ? AND kind = ?',
      whereArgs: [profile, sourceId, kind.name],
    );
    return {for (final r in rows) r['item_id'] as String};
  }

  Future<bool> isFavorite(
    String sourceId,
    ContentKind kind,
    String itemId, {
    String? profileId,
  }) async {
    final profile = _favoriteProfileOrBound(profileId);
    final rows = await _db.query(
      'favorites',
      columns: ['item_id'],
      where: 'profile_id = ? AND source_id = ? AND kind = ? AND item_id = ?',
      whereArgs: [profile, sourceId, kind.name, itemId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  String _favoriteProfileOrBound(String? profileId) => profileId == null
      ? _favoritesProfileId
      : _normalizeFavoritesProfile(profileId);

  /// Adds or removes a favorite in [profileId] (default: the bound profile).
  /// Returns the new favorited state.
  ///
  /// Also queues the change for the next cloud push
  /// ([recordFavoriteChange]) — this is the single entry point for a *user*
  /// favoriting something, while the cloud pull mirrors the profile through
  /// [clearFavorites]/[setFavorites] instead, precisely so it doesn't queue the
  /// cloud's own state straight back at it.
  Future<bool> setFavorite(
    String sourceId,
    ContentKind kind,
    String itemId,
    bool favorite, {
    String? profileId,
  }) async {
    final profile = _favoriteProfileOrBound(profileId);
    if (favorite) {
      await _db.insert('favorites', {
        'profile_id': profile,
        'source_id': sourceId,
        'kind': kind.name,
        'item_id': itemId,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } else {
      await _db.delete(
        'favorites',
        where: 'profile_id = ? AND source_id = ? AND kind = ? AND item_id = ?',
        whereArgs: [profile, sourceId, kind.name, itemId],
      );
    }
    // Queued **after** the favorite is written, and in its own statement: the
    // outbox is a record of committed intent, so if the write above throws
    // there must be nothing queued to push. The reverse order would let the
    // cloud be told about a change that never happened locally.
    await recordFavoriteChange(
      sourceId,
      kind,
      itemId,
      favorite,
      profileId: profile,
    );
    return favorite;
  }

  // ── favorites outbox (pending cloud delta) ────────────────────────────────

  /// Records a local favorite change for the next cloud push.
  ///
  /// Keyed on the favorite's identity, so toggling one item repeatedly leaves a
  /// single row carrying its latest state rather than a queue of presses. A
  /// no-op when the row is already in that state.
  ///
  /// Deliberately **not** called by the cloud *pull*: applying the cloud's own
  /// state is not a local change, and queueing it would push the cloud's data
  /// straight back at it — and, worse, resurrect anything the pull had just
  /// deleted.
  /// Fires after a local favorite change is queued in the outbox.
  ///
  /// Lets the cloud auto-sync react without every favorite-toggling widget
  /// having to know it exists — `setFavorite` is already the one choke point
  /// for user intent, so the signal belongs here rather than threaded through
  /// the UI.
  Stream<void> get favoritesChanged => _favoritesChanged.stream;
  final StreamController<void> _favoritesChanged =
      StreamController<void>.broadcast();

  /// Fires when a source's cached guide has been replaced, carrying that
  /// source's id.
  ///
  /// The EPG refresh runs behind `LibraryRepository.load`'s returned snapshot
  /// (see [epgIngest]), so the guide lands *after* the channel list is already
  /// on screen. Without this the live list would keep showing whatever now/next
  /// it read before the refresh until its one-minute poll came round — up to a
  /// minute of a visibly stale guide right after the user asked for a refresh.
  Stream<String> get epgChanged => _epgChanged.stream;
  final StreamController<String> _epgChanged =
      StreamController<String>.broadcast();

  /// Announces that [sourceId]'s guide has been replaced.
  void notifyEpgChanged(String sourceId) {
    if (!_epgChanged.isClosed) _epgChanged.add(sourceId);
  }

  /// The single slot every background EPG refresh runs in.
  ///
  /// It lives on the database rather than on `LibraryRepository` because the
  /// resource being contended for is *this connection*: sqflite serialises all
  /// work on it, repositories are built and discarded per source, and two
  /// overlapping guide ingests would queue against each other with neither
  /// aware the other exists. Everything sharing a database therefore shares the
  /// slot, with no call site having to pass one around.
  final EpgIngestCoordinator epgIngest = EpgIngestCoordinator();

  /// Fires when favorites were rewritten by something other than the user —
  /// today only the cloud pull, via [notifyFavoritesReplaced].
  ///
  /// Kept separate from [favoritesChanged] on purpose: that one means "the user
  /// changed something, push it", and feeding a pull into it would push the
  /// cloud's own state straight back. This one means "re-read, your in-memory
  /// set is stale", which is what the favorites controllers need — otherwise a
  /// background pull leaves the on-screen stars disagreeing with the database
  /// until an unrelated reload, and the next toggle writes from a stale set.
  Stream<void> get favoritesReplaced => _favoritesReplaced.stream;
  final StreamController<void> _favoritesReplaced =
      StreamController<void>.broadcast();

  /// Announces that favorites were replaced wholesale (the cloud pull).
  void notifyFavoritesReplaced() {
    if (!_favoritesReplaced.isClosed) _favoritesReplaced.add(null);
  }

  Future<void> recordFavoriteChange(
    String sourceId,
    ContentKind kind,
    String itemId,
    bool favorite, {
    String? profileId,
  }) async {
    final profile = _favoriteProfileOrBound(profileId);
    await _db.insert('favorites_outbox', {
      'profile_id': profile,
      'source_id': sourceId,
      'kind': kind.name,
      'item_id': itemId,
      'op': favorite ? 'add' : 'remove',
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (!_favoritesChanged.isClosed) _favoritesChanged.add(null);
  }

  /// Pending favorite changes for [profileId] (default: the bound profile),
  /// oldest first.
  Future<List<({String sourceId, ContentKind kind, String itemId, bool add})>>
  readFavoritesOutbox({String? profileId}) async {
    final profile = _favoriteProfileOrBound(profileId);
    final rows = await _db.query(
      'favorites_outbox',
      where: 'profile_id = ?',
      whereArgs: [profile],
      orderBy: 'updated_at',
    );
    return [
      for (final row in rows)
        if (ContentKind.values.asNameMap()[row['kind'] as String]
            case final kind?)
          (
            sourceId: row['source_id'] as String,
            kind: kind,
            itemId: row['item_id'] as String,
            add: row['op'] == 'add',
          ),
    ];
  }

  /// Clears outbox rows that a push has now delivered.
  ///
  /// Takes the exact entries that were pushed rather than truncating the table:
  /// a toggle made *while* the push was in flight has already replaced its row,
  /// and clearing wholesale would drop that change on the floor. Rows whose
  /// `op` no longer matches what was pushed are therefore left alone.
  Future<void> clearFavoritesOutbox(
    List<({String sourceId, ContentKind kind, String itemId, bool add})>
    delivered, {
    String? profileId,
  }) async {
    if (delivered.isEmpty) return;
    final profile = _favoriteProfileOrBound(profileId);
    var batch = _db.batch();
    var pending = 0;
    for (final entry in delivered) {
      batch.delete(
        'favorites_outbox',
        where:
            'profile_id = ? AND source_id = ? AND kind = ? AND item_id = ? '
            'AND op = ?',
        whereArgs: [
          profile,
          entry.sourceId,
          entry.kind.name,
          entry.itemId,
          entry.add ? 'add' : 'remove',
        ],
      );
      if (++pending >= _writeBatchChunk) {
        await batch.commit(noResult: true);
        batch = _db.batch();
        pending = 0;
      }
    }
    if (pending > 0) await batch.commit(noResult: true);
  }

  // ── watch state outbox (pending cloud delta) ──────────────────────────────

  /// Fires after a local watch-state change is queued in the outbox.
  ///
  /// The watch auto-sync listens here instead of at every player call site,
  /// for the same reason [favoritesChanged] exists: the DB writers are the one
  /// place every user action already funnels through.
  Stream<void> get watchChanged => _watchChanged.stream;
  final StreamController<void> _watchChanged =
      StreamController<void>.broadcast();

  /// Fires when the player reports that it has *stopped* watching a title —
  /// closed, stepped to a sibling, or finished.
  ///
  /// A position write alone is not a reason to talk to the server (the player
  /// saves one every 30 s of continuous playback); this is the "we are done
  /// here, send what is queued" signal behind the debounced push.
  Stream<void> get watchSyncRequested => _watchSyncRequested.stream;
  final StreamController<void> _watchSyncRequested =
      StreamController<void>.broadcast();

  /// Asks the watch auto-sync to send anything pending without waiting out its
  /// debounce. Purely local; a no-op when nothing is listening.
  void requestWatchSync() {
    if (!_watchSyncRequested.isClosed) _watchSyncRequested.add(null);
  }

  /// Fires when watch state was rewritten by something other than the user —
  /// today only the cloud pull, via [notifyWatchReplaced]. The "you are stale,
  /// re-read" half, kept apart from [watchChanged]'s "push this".
  Stream<void> get watchReplaced => _watchReplaced.stream;
  final StreamController<void> _watchReplaced =
      StreamController<void>.broadcast();

  /// Announces that watch state was replaced wholesale (the cloud pull).
  void notifyWatchReplaced() {
    if (!_watchReplaced.isClosed) _watchReplaced.add(null);
  }

  /// Queues one title's state for the next cloud push.
  ///
  /// Replaces the previous row for the same title, so a position tick every
  /// 30 s of playback is still one queued row. Kinds without watch state
  /// (live/seasons) are never queued: they are not part of the synced set, and
  /// queueing them would send the cloud entries its validator rejects.
  Future<void> _queueWatchState(WatchState state) async {
    if (!WatchState.accepts(state.kind)) return;
    await _db.insert('watch_outbox', {
      'source_id': state.sourceId,
      'kind': state.kind.name,
      'item_id': state.itemId,
      'position_ms': state.positionMs,
      'duration_ms': state.durationMs,
      'watched': state.watched ? 1 : 0,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (!_watchChanged.isClosed) _watchChanged.add(null);
  }

  /// Pending watch-state changes, oldest first.
  Future<List<WatchState>> readWatchOutbox() async {
    final rows = await _db.query('watch_outbox', orderBy: 'updated_at');
    return [
      for (final row in rows)
        if (ContentKind.values.asNameMap()[row['kind'] as String]
            case final kind?)
          if (WatchState.accepts(kind))
            WatchState(
              sourceId: row['source_id'] as String,
              kind: kind,
              itemId: row['item_id'] as String,
              positionMs: (row['position_ms'] as int?) ?? 0,
              durationMs: (row['duration_ms'] as int?) ?? 0,
              watched: (row['watched'] as int? ?? 0) != 0,
              updatedAtMs: (row['updated_at'] as int?) ?? 0,
            ),
    ];
  }

  /// Clears outbox rows a push has now delivered.
  ///
  /// Takes the exact entries that were sent and matches their `updated_at` too:
  /// a position written *while* the push was in flight has already replaced its
  /// row with a newer stamp, and must survive to be sent next time.
  Future<void> clearWatchOutbox(List<WatchState> delivered) async {
    if (delivered.isEmpty) return;
    var batch = _db.batch();
    var pending = 0;
    for (final entry in delivered) {
      final stamp = entry.updatedAtMs;
      if (stamp == null) continue;
      batch.delete(
        'watch_outbox',
        where: 'source_id = ? AND kind = ? AND item_id = ? AND updated_at = ?',
        whereArgs: [entry.sourceId, entry.kind.name, entry.itemId, stamp],
      );
      if (++pending >= _writeBatchChunk) {
        await batch.commit(noResult: true);
        batch = _db.batch();
        pending = 0;
      }
    }
    if (pending > 0) await batch.commit(noResult: true);
  }

  /// The merged local view of watch state for [sourceIds]: a resume point where
  /// one exists, else the watched mark.
  ///
  /// The two tables are mutually exclusive by construction
  /// ([savePlaybackPosition] clears one when writing the other), so a duplicate
  /// key can only come from a stale row; the newer stamp wins.
  Future<List<WatchState>> readWatchStates(Iterable<String> sourceIds) async {
    final ids = sourceIds.toSet().toList();
    if (ids.isEmpty) return const [];
    final marks = List.filled(ids.length, '?').join(', ');
    final positions = await _db.rawQuery(
      'SELECT source_id, kind, item_id, position_ms, duration_ms, updated_at '
      'FROM playback_positions WHERE source_id IN ($marks)',
      ids,
    );
    final watched = await _db.rawQuery(
      'SELECT source_id, kind, item_id, updated_at FROM watched_media '
      'WHERE source_id IN ($marks)',
      ids,
    );

    final byKey = <String, WatchState>{};
    final stamps = <String, int>{};
    for (final row in positions) {
      final kind = ContentKind.values.asNameMap()[row['kind'] as String];
      if (kind == null || !WatchState.accepts(kind)) continue;
      final state = WatchState(
        sourceId: row['source_id'] as String,
        kind: kind,
        itemId: row['item_id'] as String,
        positionMs: (row['position_ms'] as int?) ?? 0,
        durationMs: (row['duration_ms'] as int?) ?? 0,
      );
      byKey[state.key] = state;
      stamps[state.key] = (row['updated_at'] as int?) ?? 0;
    }
    for (final row in watched) {
      final kind = ContentKind.values.asNameMap()[row['kind'] as String];
      if (kind == null || !WatchState.accepts(kind)) continue;
      final state = WatchState(
        sourceId: row['source_id'] as String,
        kind: kind,
        itemId: row['item_id'] as String,
        watched: true,
      );
      final stamp = (row['updated_at'] as int?) ?? 0;
      final previous = stamps[state.key];
      if (previous != null && previous > stamp) continue;
      byKey[state.key] = state;
      stamps[state.key] = stamp;
    }
    return byKey.values.toList();
  }

  /// Display metadata (title/year/poster) for [states], keyed by
  /// [WatchState.key], read from the local catalogue.
  ///
  /// Filled at **push** time rather than stored with the outbox: the catalogue
  /// row is the truth and may have been refreshed since the outbox row was
  /// written, and the id is all the playback writers ever had. An item the
  /// catalogue no longer holds is simply absent — the push then sends no
  /// metadata, and the server keeps the snapshot another device stored.
  Future<Map<String, WatchMeta>> readWatchMetadata(
    Iterable<WatchState> states,
  ) async {
    final groups = <String, List<WatchState>>{};
    for (final state in states) {
      if (!WatchState.accepts(state.kind)) continue;
      (groups['${state.sourceId}\u0000${state.kind.name}'] ??= []).add(state);
    }
    final out = <String, WatchMeta>{};
    for (final group in groups.values) {
      final first = group.first;
      final byId = {
        for (final item in await readMediaItemsByIds(
          first.sourceId,
          first.kind,
          [for (final state in group) state.itemId],
        ))
          item.id: item,
      };
      for (final state in group) {
        final item = byId[state.itemId];
        if (item == null) continue;
        out[state.key] = WatchMeta(
          title: item.title,
          year: (item.year ?? '').trim(),
          poster: (item.poster ?? '').trim(),
          backdrop: (item.backdrop ?? '').trim(),
        );
      }
    }
    return out;
  }

  /// Applies states pulled from the cloud (or a plan's clears) in one
  /// transaction, **without** queueing them back at the server — the same rule
  /// `setFavorites`/`clearFavorites` follow.
  Future<void> applyWatchStates(Iterable<WatchState> states) async {
    final list = [
      for (final state in states)
        if (WatchState.accepts(state.kind)) state,
    ];
    if (list.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction((txn) async {
      for (final state in list) {
        final where = 'source_id = ? AND kind = ? AND item_id = ?';
        final args = [state.sourceId, state.kind.name, state.itemId];
        if (state.watched) {
          await txn.delete('playback_positions', where: where, whereArgs: args);
          await txn.insert('watched_media', {
            'source_id': state.sourceId,
            'kind': state.kind.name,
            'item_id': state.itemId,
            'updated_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        } else if (state.positionMs > 0) {
          await txn.delete('watched_media', where: where, whereArgs: args);
          await txn.insert('playback_positions', {
            'source_id': state.sourceId,
            'kind': state.kind.name,
            'item_id': state.itemId,
            'position_ms': state.positionMs,
            'duration_ms': state.durationMs,
            'updated_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          await txn.delete('playback_positions', where: where, whereArgs: args);
          await txn.delete('watched_media', where: where, whereArgs: args);
        }
      }
    });
  }

  /// Removes every favorite of [kind] for [sourceId] in one statement.
  ///
  /// Exists for the cloud pull, which mirrors the profile: it used to read the
  /// existing ids back and call [setFavorite] once per row, each of those its
  /// own implicit transaction (and its own fsync on desktop).
  ///
  /// [profileId] is the profile being mirrored, not necessarily the bound one —
  /// the pull names it explicitly.
  Future<void> clearFavorites(
    String sourceId,
    ContentKind kind, {
    String? profileId,
  }) async {
    final profile = _favoriteProfileOrBound(profileId);
    await _db.delete(
      'favorites',
      where: 'profile_id = ? AND source_id = ? AND kind = ?',
      whereArgs: [profile, sourceId, kind.name],
    );
  }

  /// Marks [itemIds] as favorites of [kind] for [sourceId] in a single
  /// transaction. Same row semantics as [setFavorite] with `favorite: true`
  /// (upsert, `created_at` = now), just not one transaction per id.
  Future<void> setFavorites(
    String sourceId,
    ContentKind kind,
    Iterable<String> itemIds, {
    String? profileId,
  }) async {
    final profile = _favoriteProfileOrBound(profileId);
    final ids = itemIds.toList();
    if (ids.isEmpty) return;
    final createdAt = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction((txn) async {
      var batch = txn.batch();
      var pending = 0;
      for (final itemId in ids) {
        batch.insert('favorites', {
          'profile_id': profile,
          'source_id': sourceId,
          'kind': kind.name,
          'item_id': itemId,
          'created_at': createdAt,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      if (pending > 0) await batch.commit(noResult: true);
    });
  }

  // ── channels / categories ───────────────────────────────────────────────

  Future<DateTime?> lastSynced(String sourceId) =>
      _readTime('synced_at', sourceId);

  Future<DateTime?> lastEpgSynced(String sourceId) =>
      _readTime('epg_synced_at', sourceId);

  /// Forgets when [sourceId]'s guide was last fetched, so the next load
  /// refetches it instead of serving the cache.
  ///
  /// `LibraryRepository._ensureEpg` skips the fetch entirely while the guide is
  /// younger than its max age, which is the right default for a background
  /// refresh but wrong after the *set of guides* changes: adding an EPG guide
  /// would otherwise do nothing visible for hours, reading as a broken feature.
  ///
  /// Deliberately leaves the cached `programmes` in place. Clearing them would
  /// blank every channel's EPG for however long the refetch takes — and if it
  /// fails, for the whole retry interval — where keeping them means the worst
  /// case is the guide the user already had.
  Future<void> invalidateEpg(String sourceId) async {
    await _db.update(
      'sources',
      {'epg_synced_at': null},
      where: 'id = ?',
      whereArgs: [sourceId],
    );
  }

  /// Returns aggregate cache size and last-successful-refresh values without
  /// exposing any provider URLs, credentials, or row contents.
  Future<CacheStats> cacheStats(String sourceId) async {
    Future<int> count(String table) async {
      final rows = await _db.rawQuery(
        'SELECT COUNT(*) AS n FROM $table WHERE source_id = ?',
        [sourceId],
      );
      return (rows.first['n'] as int?) ?? 0;
    }

    return CacheStats(
      channels: await count('channels'),
      programmes: await count('programmes'),
      mediaItems: await count('media_items'),
      lastChannelRefresh: await lastSynced(sourceId),
      lastEpgRefresh: await lastEpgSynced(sourceId),
    );
  }

  /// Every table that stores per-source rows, deleted together when a source is
  /// forgotten.
  ///
  /// `sources` is not here: it is keyed by `id`, not `source_id`, and is
  /// deleted separately.
  static const List<String> _sourceScopedTables = [
    'categories',
    'channels',
    'external_metadata',
    'favorites',
    'favorites_outbox',
    'media_categories',
    'media_enrichment',
    'media_items',
    'media_page_state',
    'media_sync',
    'playback_positions',
    'programmes',
    'epg_active',
    'watch_outbox',
    'watched_media',
    'ignored_media',
  ];

  /// Deletes every cached row of [sourceId], including its `sources` record.
  ///
  /// **Deleting a source config is not deleting its cache.** `SourcesScreen`
  /// dropped only the config, leaving the guide behind: with a 688k-row guide
  /// that was 554 MiB of a 792 MiB database still sitting in a file no screen
  /// could reach, and no `VACUUM` could reclaim it because the rows were still
  /// live.
  ///
  /// Favourites, positions and watched marks go too: they are cloud-synced
  /// (the profile keeps them), and a removed source is not one the UI can
  /// reach. One transaction, so a kill cannot leave half a source behind.
  Future<void> purgeSourceData(String sourceId, {int chunk = 5000}) async {
    for (final table in _sourceScopedTables) {
      await _deleteInChunks(
        table,
        'source_id = ?',
        [sourceId],
        chunk: chunk,
      );
    }
    await _db.delete('sources', where: 'id = ?', whereArgs: [sourceId]);
  }

  /// Deletes rows matching [where] in bounded transactions, yielding between
  /// them.
  ///
  /// A single `DELETE` of a 343k-row guide held the app's only database
  /// connection for ~50 s at boot (`sqflite`'s "database has been locked for
  /// 0:00:10" warnings): every screen read queued behind it. Chunking keeps
  /// each transaction short enough to sit between frames, and the tiny delay
  /// lets a queued reader through instead of losing the race repeatedly.
  Future<int> _deleteInChunks(
    String table,
    String where,
    List<Object?> args, {
    int chunk = 5000,
  }) async {
    var total = 0;
    while (true) {
      final removed = await _db.delete(
        table,
        where: '$where AND rowid IN '
            '(SELECT rowid FROM $table WHERE $where LIMIT $chunk)',
        whereArgs: [...args, ...args],
      );
      total += removed;
      if (removed < chunk) return total;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Purges cached data for sources that are no longer configured.
  ///
  /// Covers every path that drops a config without touching the cache — the
  /// cloud pull replacing a panel's source list, an old build's delete, a
  /// source removed on another device. [liveIds] is the configured source list
  /// read at boot; **an empty list is ignored**, so a failed keychain read
  /// cannot wipe the cache of a working install.
  ///
  /// Unawaited from `main` (see `pruneExpiredProgrammes`): housekeeping must
  /// never hold the first frame.
  Future<int> pruneOrphanedSources(Set<String> liveIds) async {
    if (liveIds.isEmpty) return 0;
    final rows = await _db.rawQuery(
      'SELECT id FROM sources '
      'UNION SELECT DISTINCT source_id FROM channels '
      'UNION SELECT DISTINCT source_id FROM media_items '
      'UNION SELECT DISTINCT source_id FROM programmes',
    );
    var purged = 0;
    for (final row in rows) {
      final id = row['id'] as String?;
      if (id == null || liveIds.contains(id)) continue;
      await purgeSourceData(id);
      purged++;
    }
    return purged;
  }

  Future<DateTime?> _readTime(String column, String sourceId) async {    final rows = await _db.query(
      'sources',
      columns: [column],
      where: 'id = ?',
      whereArgs: [sourceId],
    );
    final v = rows.isEmpty ? null : rows.first[column];
    return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v as int);
  }

  /// Cached categories for a source, **in the provider's own order**.
  ///
  /// This used to be `ORDER BY title`, and that made the category pane change
  /// order depending on where the snapshot came from: a fresh load shows
  /// `Source.categories()` — the provider's arrangement, which is the one the
  /// user recognises — while every subsequent cached load re-sorted it
  /// alphabetically. So the pane silently reshuffled between a forced refresh
  /// and the next app start, and once Favorites started deriving their order
  /// from the category order (`favorites_order.dart`), the favorites list
  /// reshuffled with it.
  ///
  /// **`rowid` is the provider's position, because this table is never patched
  /// in place.** [replaceLibrary] deletes the source's rows and re-inserts the
  /// whole list, in list order, inside one transaction; sqflite's batch keeps
  /// that order, so SQLite hands out ascending rowids along it. That full
  /// rewrite is what makes an implicit rowid sound here rather than a stored
  /// `position` column — the column would be a second copy of a number the
  /// table already has, bought with a schema migration. **If a path is ever
  /// added that updates categories in place, add the column instead.**
  ///
  /// Two things that look like hazards and aren't: `VACUUM` renumbers rowids on
  /// a table with no `INTEGER PRIMARY KEY`, but it rewrites rows *in rowid
  /// order*, so relative order survives — and nothing in this app vacuums
  /// anyway. A duplicate category id inside one provider payload is collapsed
  /// by `ConflictAlgorithm.replace` and takes the *later* position, which is
  /// the same row the old alphabetical read would have shown.
  Future<List<Category>> readCategories(String sourceId) async {
    final rows = await _db.query(
      'categories',
      where: 'source_id = ?',
      whereArgs: [sourceId],
      orderBy: 'rowid',
    );
    return rows
        .map(
          (r) => Category(id: r['id'] as String, title: r['title'] as String),
        )
        .toList();
  }

  Future<List<Channel>> readChannels(String sourceId) async {
    final rows = await _db.query(
      'channels',
      where: 'source_id = ?',
      whereArgs: [sourceId],
      orderBy: 'number, name',
    );
    // Synchronous mapping, no crypto: the returned channels keep their locator
    // SEALED in `extra['secretLocator']`. Decrypting 250k rows to play one of
    // them was the dominant cost of a cached start; `revealChannel` opens the
    // one model that is about to be played instead. See CLAUDE.md "Sealed
    // playback locators".
    return [
      for (final row in rows) _channelFromRow(row, _decodeExtra(row['extra'])),
    ];
  }

  /// Every favorited live channel across *all* sources, each paired with the
  /// id of the source that owns it, for [profileId] (default: the bound
  /// profile).
  ///
  /// Backs the cross-source ("all sources") Favorites view. Favorites are
  /// already stored cross-source — the `favorites` primary key is
  /// `(profile_id, source_id, kind, item_id)` — so this needs no catalog to be
  /// loaded and no source to be active: it reads the `channels` rows every
  /// source left behind the last time it was opened.
  ///
  /// Rows whose channel is no longer cached are skipped by the inner join
  /// rather than surfaced as ghosts: a favorite can outlive the catalog row it
  /// points at (a refresh replaces `channels`, and `favorites` deliberately
  /// survives that — see [_createFavorites]).
  ///
  /// Like [readChannels] this maps synchronously with no crypto, so the
  /// channels come back with their locators **sealed**; the caller reveals the
  /// one it is about to play through the owning source's repository. See
  /// CLAUDE.md "Sealed playback locators".
  Future<List<({String sourceId, Channel channel})>>
  readFavoriteChannelsAcrossSources({String? profileId}) async {
    final profile = _favoriteProfileOrBound(profileId);
    final rows = await _db.rawQuery(
      '''
      SELECT c.*, f.created_at AS favorited_at
        FROM favorites f
        JOIN channels c
          ON c.source_id = f.source_id AND c.id = f.item_id
       WHERE f.profile_id = ? AND f.kind = ?
       ORDER BY c.number, c.name
    ''',
      [profile, ContentKind.live.name],
    );
    return [
      for (final row in rows)
        (
          sourceId: row['source_id'] as String,
          channel: _channelFromRow(row, _decodeExtra(row['extra'])),
        ),
    ];
  }

  /// Decrypts the sealed playback locator on a cached [channel] so it can be
  /// handed to the owning [Source]. A no-op for a channel that already carries
  /// plaintext locators (one straight off the provider), so it is always safe
  /// to call. Only [LibraryRepository] should need this.
  Future<Channel> revealChannel(Channel channel) async {
    if (!hasSealedLocator(channel.extra)) return channel;
    return Channel(
      id: channel.id,
      name: channel.name,
      logo: channel.logo,
      categoryId: channel.categoryId,
      number: channel.number,
      archiveDays: channel.archiveDays,
      extra: await restoreSecretLocators(channel.extra, _vault),
    );
  }

  // ── movies / series / generic media ──────────────────────────────────────

  Future<DateTime?> lastMediaSynced(String sourceId, ContentKind kind) async {
    final rows = await _db.query(
      'media_sync',
      columns: ['synced_at'],
      where: 'source_id = ? AND kind = ?',
      whereArgs: [sourceId, kind.name],
    );
    if (rows.isEmpty) return null;
    return DateTime.fromMillisecondsSinceEpoch(rows.first['synced_at'] as int);
  }

  Future<({DateTime syncedAt, int loadedPages, int totalPages})?>
  mediaSyncState(
    String sourceId,
    ContentKind kind, {
    String? categoryId,
    String? parentId,
  }) async {
    final categoryKey = categoryId ?? '';
    final parentKey = parentId ?? '';
    final pageRows = await _db.query(
      'media_page_state',
      where: 'source_id = ? AND kind = ? AND parent_id = ? AND category_id = ?',
      whereArgs: [sourceId, kind.name, parentKey, categoryKey],
    );
    if (pageRows.isNotEmpty) {
      final row = pageRows.first;
      return (
        syncedAt: DateTime.fromMillisecondsSinceEpoch(row['synced_at'] as int),
        loadedPages: row['loaded_pages'] as int? ?? 1,
        totalPages: row['total_pages'] as int? ?? 1,
      );
    }
    if (categoryId != null || parentId != null) return null;
    final rows = await _db.query(
      'media_sync',
      where: 'source_id = ? AND kind = ?',
      whereArgs: [sourceId, kind.name],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return (
      syncedAt: DateTime.fromMillisecondsSinceEpoch(row['synced_at'] as int),
      loadedPages: row['loaded_pages'] as int? ?? 1,
      totalPages: row['total_pages'] as int? ?? 1,
    );
  }

  /// Cached media categories for a source/kind, in the provider's own order —
  /// same reasoning as [readCategories], including why `rowid` is the position.
  ///
  /// `replaceMediaLibrary`'s one asymmetry is harmless here: the paged
  /// (`parentId != null`) path re-inserts the categories without deleting them
  /// first, so `ConflictAlgorithm.replace` moves every one of them to fresh
  /// rowids — but it re-inserts the *whole* list in list order, so their order
  /// relative to each other is unchanged.
  Future<List<MediaCategory>> readMediaCategories(
    String sourceId,
    ContentKind kind,
  ) async {
    final rows = await _db.query(
      'media_categories',
      where: 'source_id = ? AND kind = ?',
      whereArgs: [sourceId, kind.name],
      orderBy: 'rowid',
    );
    return rows
        .map(
          (r) => MediaCategory(
            id: r['id'] as String,
            title: r['title'] as String,
            kind: kind,
          ),
        )
        .toList();
  }

  Future<List<MediaItem>> readMediaItems(
    String sourceId,
    ContentKind kind, {
    String? categoryId,
    String? parentId,
  }) async {
    final where = StringBuffer('source_id = ? AND kind = ?');
    final args = <Object?>[sourceId, kind.name];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    if (parentId != null) {
      where.write(' AND parent_id = ?');
      args.add(parentId);
    }
    final rows = await _db.query(
      'media_items',
      where: where.toString(),
      whereArgs: args,
      orderBy: 'display_order, title',
    );
    return _readMediaItems(rows, kind);
  }

  /// The cached media items among [ids] (any order). Used to materialize the
  /// "Continue watching" rail from saved playback positions.
  Future<List<MediaItem>> readMediaItemsByIds(
    String sourceId,
    ContentKind kind,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return const [];
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await _db.query(
      'media_items',
      where: 'source_id = ? AND kind = ? AND id IN ($placeholders)',
      whereArgs: [sourceId, kind.name, ...ids],
    );
    return _readMediaItems(rows, kind);
  }

  /// Synchronous, no crypto — items stay sealed. See [readChannels].
  static List<MediaItem> _readMediaItems(
    List<Map<String, Object?>> rows,
    ContentKind kind,
  ) => [
    for (final row in rows)
      _mediaItemFromRow(row, kind, _decodeExtra(row['extra'])),
  ];

  /// A **window** of the cached catalogue, in the grid's own order.
  ///
  /// This is the lazy read the VOD tab pages with. One query for the whole
  /// catalogue is not a read, it is an allocation: sqflite encodes the entire
  /// result into a single platform-channel message, and a 29k-item catalogue
  /// (descriptions, artwork, provider `extra`) reached 162 MB and took the
  /// process down inside `StandardMessageCodec` (`OutOfMemoryError`, "the app
  /// vanished on the VOD tab with All categories"). A window keeps every
  /// message a few megabytes, and the count beside it tells the caller when to
  /// stop.
  ///
  /// The order is SQL's, not Dart's, because a comparator over the loaded
  /// window would sort each page separately — see [MediaOrder]. Undated rows
  /// sort **last in both directions**, exactly as `_byRelease` documents: a row
  /// with no date is neither the oldest nor the newest, so flipping the control
  /// must not move it to the other end. `sort_date IS NULL` (a row ingested
  /// before v17) is treated as undated until `backfillMediaSortDates` reaches
  /// it.
  Future<({List<MediaItem> items, int total})> readMediaItemsPage(
    String sourceId,
    ContentKind kind, {
    String? categoryId,
    String? parentId,
    required MediaOrder order,
    required int offset,
    required int limit,
  }) async {
    final where = StringBuffer('source_id = ? AND kind = ?');
    final args = <Object?>[sourceId, kind.name];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    if (parentId != null) {
      where.write(' AND parent_id = ?');
      args.add(parentId);
    }
    final whereSql = where.toString();
    return _db.transaction((txn) async {
      final counted = await txn.rawQuery(
        'SELECT COUNT(*) AS n FROM media_items WHERE $whereSql',
        args,
      );
      final total = (counted.first['n'] as num?)?.toInt() ?? 0;
      final rows = await txn.query(
        'media_items',
        where: whereSql,
        whereArgs: args,
        orderBy: _mediaOrderBy(order),
        limit: limit,
        offset: offset,
      );
      return (items: _readMediaItems(rows, kind), total: total);
    });
  }

  /// The SQL for [MediaOrder]. `COALESCE(sort_date, 0) = 0` puts both "no date"
  /// and "not backfilled yet" last **in either direction** — a 0 is never a
  /// date, and `ORDER BY x DESC` alone would float it to the top.
  static String _mediaOrderBy(MediaOrder order) => switch (order) {
    MediaOrder.releaseDateDesc =>
      'CASE WHEN COALESCE(sort_date, 0) = 0 THEN 1 ELSE 0 END, '
          'sort_date DESC, display_order, title, id',
    MediaOrder.releaseDateAsc =>
      'CASE WHEN COALESCE(sort_date, 0) = 0 THEN 1 ELSE 0 END, '
          'sort_date ASC, display_order, title, id',
    // `NOCASE` matches the grid's case-insensitive name order for the Latin
    // titles panels overwhelmingly ship; Cyrillic case still differs from
    // Dart's `toLowerCase`, which is why the sort *direction* is applied here
    // rather than by re-sorting a page with the comparator.
    MediaOrder.titleAsc => 'title COLLATE NOCASE ASC, display_order, id',
    MediaOrder.titleDesc => 'title COLLATE NOCASE DESC, display_order, id',
    MediaOrder.providerOrder => 'display_order, title, id',
  };

  /// Fills `sort_date` for rows written before v17, in bounded batches.
  ///
  /// Deliberately **not** part of `onUpgrade`: a 60k-row backfill inside the
  /// open transaction would hold the first frame for seconds on a phone, and a
  /// migration that long is a migration that can be killed half way. Running it
  /// from `main()` unawaited makes it resumable (rows are selected by
  /// `sort_date IS NULL`), cheap per batch, and harmless if it never finishes:
  /// an uncomputed row sorts as an undated one, which is the documented
  /// behaviour for a row whose provider gave no date.
  ///
  /// Undated rows are written as `0`, not NULL, so the selection terminates.
  Future<int> backfillMediaSortDates({int batch = 2000}) async {
    var updated = 0;
    while (true) {
      final rows = await _db.query(
        'media_items',
        columns: ['source_id', 'kind', 'id', 'year'],
        where: 'sort_date IS NULL',
        limit: batch,
      );
      if (rows.isEmpty) return updated;
      final updates = _db.batch();
      for (final row in rows) {
        updates.update(
          'media_items',
          {'sort_date': releaseSortKey(row['year'] as String?) ?? 0},
          where: 'source_id = ? AND kind = ? AND id = ?',
          whereArgs: [row['source_id'], row['kind'], row['id']],
        );
      }
      await updates.commit(noResult: true);
      updated += rows.length;
      if (rows.length < batch) return updated;
    }
  }

  /// The [MediaItem] counterpart of [revealChannel]: decrypts the sealed
  /// playback locator so the model can be handed to the owning [Source]. A
  /// no-op when the item already carries plaintext locators.
  Future<MediaItem> revealMediaItem(MediaItem item) async {
    if (!hasSealedLocator(item.extra)) return item;
    return item.copyWith(
      extra: await restoreSecretLocators(item.extra, _vault),
    );
  }

  /// Builds the model from [r] with an already-decoded [extra] — see
  /// [_channelFromRow].
  static MediaItem _mediaItemFromRow(
    Map<String, Object?> r,
    ContentKind kind,
    Map<String, dynamic> extra,
  ) => MediaItem(
    id: r['id'] as String,
    title: r['title'] as String,
    kind: kind,
    parentId: r['parent_id'] as String?,
    categoryId: r['category_id'] as String?,
    poster: r['poster'] as String?,
    backdrop: r['backdrop'] as String?,
    description: r['description'] as String?,
    year: r['year'] as String?,
    rating: _readDouble(r['rating']),
    durationSeconds: _readInt(r['duration_seconds']),
    seasonNumber: _readInt(r['season_number']),
    episodeNumber: _readInt(r['episode_number']),
    providerId: r['provider_id'] as String?,
    extra: extra,
  );

  static int? _readInt(Object? value) {
    if (value is int) return value;
    if (value == null) return null;
    return int.tryParse(value.toString());
  }

  static double? _readDouble(Object? value) {
    if (value is double) return value;
    if (value is int) return value.toDouble();
    if (value == null) return null;
    return double.tryParse(value.toString());
  }

  /// Stores just the category list for a media kind without touching its
  /// items or sync state. Used by the categories-first Movies/Series load: the
  /// provider's category endpoint is cheap, so the picker can be populated
  /// before any category's catalogue is downloaded. Keeping the list in the
  /// cache also means the next cold start has the picker immediately.
  Future<void> replaceMediaCategories(
    String sourceId,
    ContentKind kind,
    List<MediaCategory> categories,
  ) async {
    await _db.transaction((txn) async {
      await txn.delete(
        'media_categories',
        where: 'source_id = ? AND kind = ?',
        whereArgs: [sourceId, kind.name],
      );
      var batch = txn.batch();
      var pending = 0;
      for (final c in categories) {
        batch.insert('media_categories', {
          'source_id': sourceId,
          'kind': kind.name,
          'id': c.id,
          'title': c.title,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      if (pending > 0) await batch.commit(noResult: true);
    });
  }

  /// [onlyIfAbsent] behaves exactly as it does on [replaceLibrary]: seed an
  /// empty cache, never overwrite a populated one, decided inside the
  /// transaction. The predicate mirrors [mediaSyncState] + a non-empty
  /// [readMediaItems] for the same `(kind, categoryId, parentId)` key, because
  /// that pair is `LibraryRepository.loadMedia`'s cache-read gate.
  Future<bool> replaceMediaLibrary(
    String sourceId,
    ContentKind kind,
    List<MediaCategory> categories,
    List<MediaItem> items, {
    String? categoryId,
    String? parentId,
    int loadedPages = 1,
    int totalPages = 1,
    bool onlyIfAbsent = false,
  }) async {
    final protectedExtras = [
      for (final item in items) await protectSecretLocators(item.extra, _vault),
    ];
    var wrote = true;
    await _db.transaction((txn) async {
      if (onlyIfAbsent &&
          await _hasMediaCache(
            txn,
            sourceId,
            kind,
            categoryId: categoryId,
            parentId: parentId,
          )) {
        wrote = false;
        return;
      }
      if (categoryId == null && parentId == null) {
        await txn.delete(
          'media_categories',
          where: 'source_id = ? AND kind = ?',
          whereArgs: [sourceId, kind.name],
        );
        await txn.delete(
          'media_items',
          where: 'source_id = ? AND kind = ?',
          whereArgs: [sourceId, kind.name],
        );
        // **A full refresh supersedes every per-category snapshot.** Each
        // category keeps its own `media_page_state` row, and `loadMedia` treats
        // that row as "the cache answers for this category" — so after a full
        // refresh the app kept serving a category from before it, and the films
        // the provider had just added appeared only once the user forced that
        // category's own refresh. Dropping these rows makes the next visit to a
        // category re-read it from the (already refreshed) provider.
        //
        // Only the top-level category snapshots: `parent_id != ''` rows belong
        // to season/episode lists, which this replace does not touch (they are
        // other `ContentKind`s).
        await txn.delete(
          'media_page_state',
          where:
              "source_id = ? AND kind = ? AND parent_id = '' "
              "AND category_id <> ''",
          whereArgs: [sourceId, kind.name],
        );
      } else {
        final where = StringBuffer('source_id = ? AND kind = ?');
        final args = <Object?>[sourceId, kind.name];
        if (categoryId != null) {
          where.write(' AND category_id = ?');
          args.add(categoryId);
        }
        if (parentId != null) {
          where.write(' AND parent_id = ?');
          args.add(parentId);
        }
        await txn.delete(
          'media_items',
          where: where.toString(),
          whereArgs: args,
        );
      }

      var batch = txn.batch();
      var pending = 0;
      // A category-scoped load also carries the provider's complete category
      // list; persist it too, otherwise a browser that only ever opened one
      // category would come back to an empty picker on the next cold start.
      if (categoryId == null ||
          (parentId == null && categories.isNotEmpty)) {
        for (final c in categories) {
          batch.insert('media_categories', {
            'source_id': sourceId,
            'kind': kind.name,
            'id': c.id,
            'title': c.title,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          if (++pending >= _writeBatchChunk) {
            await batch.commit(noResult: true);
            batch = txn.batch();
            pending = 0;
          }
        }
      }
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        batch.insert(
          'media_items',
          _mediaItemRow(
            sourceId,
            kind,
            item,
            parentId: parentId,
            displayOrder: i,
            protectedExtra: protectedExtras[i],
          ),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      // `media_sync` answers for the **whole kind** ("how much of the catalogue
      // do we hold"), so only an unfiltered write stamps it. A category load
      // used to put its own page counts here, and a phone showed a 2104-page
      // movie catalogue reporting `424/424` — "fully loaded" — off one
      // category's numbers.
      if (categoryId == null && parentId == null) {
        batch.insert('media_sync', {
          'source_id': sourceId,
          'kind': kind.name,
          'synced_at': DateTime.now().millisecondsSinceEpoch,
          'loaded_pages': loadedPages,
          'total_pages': totalPages < loadedPages ? loadedPages : totalPages,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      batch.insert('media_page_state', {
        'source_id': sourceId,
        'kind': kind.name,
        'parent_id': parentId ?? '',
        'category_id': categoryId ?? '',
        'synced_at': DateTime.now().millisecondsSinceEpoch,
        'loaded_pages': loadedPages,
        'total_pages': totalPages < loadedPages ? loadedPages : totalPages,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      pending++;
      if (pending > 0) await batch.commit(noResult: true);
    });
    return wrote;
  }

  /// Whether `(kind, categoryId, parentId)` has a media cache [loadMedia] would
  /// serve. Mirrors [mediaSyncState]'s two-tier lookup — the exact
  /// `media_page_state` key first, then the whole-kind `media_sync` row, which
  /// only answers for the unfiltered view — paired with at least one matching
  /// `media_items` row, the same two conditions the read gate applies.
  static Future<bool> _hasMediaCache(
    DatabaseExecutor txn,
    String sourceId,
    ContentKind kind, {
    String? categoryId,
    String? parentId,
  }) async {
    final pageRows = await txn.query(
      'media_page_state',
      where: 'source_id = ? AND kind = ? AND parent_id = ? AND category_id = ?',
      whereArgs: [sourceId, kind.name, parentId ?? '', categoryId ?? ''],
      limit: 1,
    );
    if (pageRows.isEmpty) {
      if (categoryId != null || parentId != null) return false;
      final syncRows = await txn.query(
        'media_sync',
        where: 'source_id = ? AND kind = ?',
        whereArgs: [sourceId, kind.name],
        limit: 1,
      );
      if (syncRows.isEmpty) return false;
    }
    final where = StringBuffer('source_id = ? AND kind = ?');
    final args = <Object?>[sourceId, kind.name];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    if (parentId != null) {
      where.write(' AND parent_id = ?');
      args.add(parentId);
    }
    final itemRows = await txn.query(
      'media_items',
      columns: ['id'],
      where: where.toString(),
      whereArgs: args,
      limit: 1,
    );
    return itemRows.isNotEmpty;
  }

  Future<void> appendMediaItems(
    String sourceId,
    ContentKind kind,
    List<MediaItem> items, {
    String? categoryId,
    String? parentId,
    required int loadedPages,
    required int totalPages,
  }) async {
    final protectedExtras = [
      for (final item in items) await protectSecretLocators(item.extra, _vault),
    ];
    await _db.transaction((txn) async {
      final startOrder = await _nextMediaDisplayOrder(
        txn,
        sourceId,
        kind,
        categoryId,
        parentId,
      );

      var batch = txn.batch();
      var pending = 0;
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        batch.insert(
          'media_items',
          _mediaItemRow(
            sourceId,
            kind,
            item,
            parentId: parentId,
            displayOrder: startOrder + i,
            protectedExtra: protectedExtras[i],
          ),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      // `media_sync` answers for the **whole kind** ("how much of the catalogue
      // do we hold"), so only an unfiltered write stamps it. A category load
      // used to put its own page counts here, and a phone showed a 2104-page
      // movie catalogue reporting `424/424` — "fully loaded" — off one
      // category's numbers.
      if (categoryId == null && parentId == null) {
        batch.insert('media_sync', {
          'source_id': sourceId,
          'kind': kind.name,
          'synced_at': DateTime.now().millisecondsSinceEpoch,
          'loaded_pages': loadedPages,
          'total_pages': totalPages < loadedPages ? loadedPages : totalPages,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      batch.insert('media_page_state', {
        'source_id': sourceId,
        'kind': kind.name,
        'parent_id': parentId ?? '',
        'category_id': categoryId ?? '',
        'synced_at': DateTime.now().millisecondsSinceEpoch,
        'loaded_pages': loadedPages,
        'total_pages': totalPages < loadedPages ? loadedPages : totalPages,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      pending++;
      if (pending > 0) await batch.commit(noResult: true);
    });
  }

  Future<int> _nextMediaDisplayOrder(
    Transaction txn,
    String sourceId,
    ContentKind kind,
    String? categoryId,
    String? parentId,
  ) async {
    final where = StringBuffer('source_id = ? AND kind = ?');
    final args = <Object?>[sourceId, kind.name];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    if (parentId != null) {
      where.write(' AND parent_id = ?');
      args.add(parentId);
    }
    final rows = await txn.query(
      'media_items',
      columns: ['MAX(display_order) AS max_order'],
      where: where.toString(),
      whereArgs: args,
    );
    final max = rows.first['max_order'] as int?;
    return max == null ? 0 : max + 1;
  }

  Map<String, Object?> _mediaItemRow(
    String sourceId,
    ContentKind kind,
    MediaItem item, {
    String? parentId,
    required int displayOrder,
    Map<String, dynamic>? protectedExtra,
  }) => {
    'source_id': sourceId,
    'kind': kind.name,
    'id': item.id,
    'title': item.title,
    'parent_id': item.parentId ?? parentId,
    'category_id': item.categoryId,
    'poster': item.poster,
    'backdrop': item.backdrop,
    'description': item.description,
    'year': item.year,
    'rating': item.rating,
    'duration_seconds': item.durationSeconds,
    'season_number': item.seasonNumber,
    'episode_number': item.episodeNumber,
    'provider_id': item.providerId,
    'extra': (protectedExtra ?? item.extra).isEmpty
        ? null
        : jsonEncode(protectedExtra ?? item.extra),
    'display_order': displayOrder,
    // The release-date key the paged read orders by (MediaOrder). Written
    // here, at the one place every media row is built, so an ingest can never
    // leave a row unsorted.
    'sort_date': releaseSortKey(item.year),
  };

  Future<void> updateMediaDisplayFields(
    String sourceId,
    List<MediaItem> items,
  ) async {
    if (items.isEmpty) return;
    var batch = _db.batch();
    var pending = 0;
    for (final item in items) {
      final extra = await protectSecretLocators(item.extra, _vault);
      batch.update(
        'media_items',
        {
          'title': item.title,
          'poster': item.poster,
          'backdrop': item.backdrop,
          'description': item.description,
          'year': item.year,
          'sort_date': releaseSortKey(item.year),
          'rating': item.rating,
          'provider_id': item.providerId,
          'extra': extra.isEmpty ? null : jsonEncode(extra),
        },
        where: 'source_id = ? AND kind = ? AND id = ?',
        whereArgs: [sourceId, item.kind.name, item.id],
      );
      if (++pending >= _writeBatchChunk) {
        await batch.commit(noResult: true);
        batch = _db.batch();
        pending = 0;
      }
    }
    if (pending > 0) await batch.commit(noResult: true);
  }

  Future<void> clearExternalMetadata({String? sourceId}) async {
    if (sourceId == null) {
      await _db.delete('external_metadata');
      return;
    }
    await _db.delete(
      'external_metadata',
      where: 'source_id = ?',
      whereArgs: [sourceId],
    );
  }

  Future<void> resetEnrichedMediaDisplayFields({String? sourceId}) async {
    final rows = await _db.query(
      'media_items',
      where: sourceId == null ? null : 'source_id = ?',
      whereArgs: sourceId == null ? null : [sourceId],
    );
    if (rows.isEmpty) return;
    var batch = _db.batch();
    var pending = 0;
    for (final row in rows) {
      // `raw` stays SEALED: none of the display fields below live in the
      // locator set, and re-running `protectSecretLocators` over a sealed map
      // finds no plaintext locators and preserves the existing ciphertext
      // verbatim (`existingEncrypted`). So this rewrite never decrypts.
      final raw = _decodeExtra(row['extra']);
      final title =
          _firstString(raw, [
            'providerTitle',
            'sourceTitle',
            'name',
            'title',
          ]) ??
          row['title'] as String;
      final protectedExtra = await protectSecretLocators(raw, _vault);
      batch.update(
        'media_items',
        {
          'title': title,
          'poster': _firstString(raw, [
            'screenshot_uri',
            'poster',
            'cover',
            'stream_icon',
            'movie_image',
            'cover_big',
          ]),
          'backdrop': _firstString(raw, [
            'backdrop',
            'background',
            'cover_big',
          ]),
          'description': _firstString(raw, ['description', 'descr', 'plot']),
          'year': _firstString(raw, ['year', 'released', 'release_date']),
          'rating': _readDouble(raw['rating_imdb'] ?? raw['rating']),
          'provider_id': _firstString(raw, [
            'tmdb_id',
            'imdb_id',
            'kinopoisk_id',
          ]),
          'extra': protectedExtra.isEmpty ? null : jsonEncode(protectedExtra),
        },
        where: 'source_id = ? AND kind = ? AND id = ?',
        whereArgs: [row['source_id'], row['kind'], row['id']],
      );
      if (++pending >= _writeBatchChunk) {
        await batch.commit(noResult: true);
        batch = _db.batch();
        pending = 0;
      }
    }
    if (pending > 0) await batch.commit(noResult: true);
  }

  String? _firstString(Map<dynamic, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      final text = value.toString().trim();
      if (text.isNotEmpty && text != 'null') return text;
    }
    return null;
  }

  Future<ExternalMetadata?> readExternalMetadata(
    String sourceId,
    MediaItem item,
    String provider,
  ) async {
    final rows = await _db.query(
      'external_metadata',
      where:
          'source_id = ? AND media_kind = ? AND media_id = ? AND provider = ?',
      whereArgs: [sourceId, item.kind.name, item.id, provider],
    );
    if (rows.isEmpty) return null;
    return _rowToExternalMetadata(rows.first);
  }

  Future<Map<String, ExternalMetadata>> readExternalMetadataForItems(
    String sourceId,
    List<MediaItem> items,
    String provider,
  ) async {
    if (items.isEmpty) return const {};
    final out = <String, ExternalMetadata>{};
    final ids = items.map((item) => item.id).where((id) => id.isNotEmpty);
    final uniqueIds = ids.toSet().toList();
    for (var start = 0; start < uniqueIds.length; start += 500) {
      final chunk = uniqueIds.skip(start).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await _db.query(
        'external_metadata',
        where: 'source_id = ? AND provider = ? AND media_id IN ($placeholders)',
        whereArgs: [sourceId, provider, ...chunk],
      );
      for (final row in rows) {
        out[row['media_id'] as String] = _rowToExternalMetadata(row);
      }
    }
    return out;
  }

  Future<void> cacheExternalMetadata(
    String sourceId,
    MediaItem item,
    ExternalMetadata metadata,
  ) async {
    await _db.insert('external_metadata', {
      'source_id': sourceId,
      'media_kind': item.kind.name,
      'media_id': item.id,
      'provider': metadata.provider,
      'provider_key': metadata.providerKey,
      'title': metadata.title,
      'overview': metadata.overview,
      'poster': metadata.poster,
      'backdrop': metadata.backdrop,
      'year': metadata.year,
      'rating': metadata.rating,
      'payload': metadata.payload.isEmpty ? null : jsonEncode(metadata.payload),
      'refreshed_at': metadata.refreshedAt.millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  ExternalMetadata _rowToExternalMetadata(Map<String, Object?> row) =>
      ExternalMetadata(
        provider: row['provider'] as String,
        providerKey: row['provider_key'] as String,
        title: row['title'] as String?,
        overview: row['overview'] as String?,
        poster: row['poster'] as String?,
        backdrop: row['backdrop'] as String?,
        year: row['year'] as String?,
        rating: _readDouble(row['rating']),
        payload: row['payload'] == null
            ? const {}
            : (jsonDecode(row['payload'] as String) as Map)
                  .cast<String, dynamic>(),
        refreshedAt: DateTime.fromMillisecondsSinceEpoch(
          row['refreshed_at'] as int,
        ),
      );

  static Map<String, dynamic> _decodeExtra(Object? raw) => raw == null
      ? const {}
      : (jsonDecode(raw as String) as Map).cast<String, dynamic>();

  /// Builds the model from [r] with an already-decoded [extra], so callers
  /// that need to transform `extra` (decrypt/reveal) do it before construction
  /// instead of building a second [Channel] to swap the map in.
  static Channel _channelFromRow(
    Map<String, Object?> r,
    Map<String, dynamic> extra,
  ) => Channel(
    id: r['id'] as String,
    name: r['name'] as String,
    number: r['number'] as int?,
    logo: r['logo'] as String?,
    categoryId: r['category_id'] as String?,
    archiveDays: (r['archive_days'] as int?) ?? 0,
    extra: extra,
  );

  /// Replace all cached channels/categories for a source in one transaction.
  ///
  /// With [onlyIfAbsent] the replace becomes a **seed**: it commits only when
  /// this source has no catalog a read would serve, and the returned bool says
  /// whether it wrote. `LibraryRepository._loadChannels` uses that to let a
  /// *superseded* load fill an empty cache without ever overwriting a populated
  /// one — see the long comment there for why the two cases differ.
  ///
  /// The predicate is evaluated **inside the transaction** (so the answer
  /// cannot change between the test and the write) and is the exact complement
  /// of `_loadChannels`'s cache-read gate: `synced_at` non-null *and* at least
  /// one channel row. Any other test produces a source that reads as "no cache"
  /// yet refuses to be seeded — permanently, because the channel cache has no
  /// age check.
  Future<bool> replaceLibrary(
    String sourceId,
    String name,
    List<Category> categories,
    List<Channel> channels, {
    bool onlyIfAbsent = false,
  }) async {
    var wrote = true;
    await _db.transaction((txn) async {
      if (onlyIfAbsent && await _hasChannelCache(txn, sourceId)) {
        wrote = false;
        return;
      }
      await txn.delete(
        'categories',
        where: 'source_id = ?',
        whereArgs: [sourceId],
      );
      await txn.delete(
        'channels',
        where: 'source_id = ?',
        whereArgs: [sourceId],
      );

      var batch = txn.batch();
      var pending = 0;
      for (final c in categories) {
        batch.insert('categories', {
          'source_id': sourceId,
          'id': c.id,
          'title': c.title,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      for (final ch in channels) {
        final extra = await protectSecretLocators(ch.extra, _vault);
        batch.insert('channels', {
          'source_id': sourceId,
          'id': ch.id,
          'name': ch.name,
          'number': ch.number,
          'logo': ch.logo,
          'category_id': ch.categoryId,
          'extra': extra.isEmpty ? null : jsonEncode(extra),
          'archive_days': ch.archiveDays,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (++pending >= _writeBatchChunk) {
          await batch.commit(noResult: true);
          batch = txn.batch();
          pending = 0;
        }
      }
      if (pending > 0) await batch.commit(noResult: true);
      // Upsert the sources row WITHOUT touching epg_synced_at (or any future
      // column this method doesn't own). INSERT OR REPLACE deletes the row
      // first, which nulled EPG freshness on every channel refresh. Explicit
      // update-else-insert (no UPSERT syntax — Android <API30 ships SQLite
      // <3.24) preserves every column we don't write.
      final now = DateTime.now().millisecondsSinceEpoch;
      final updated = await txn.update(
        'sources',
        {'name': name, 'synced_at': now},
        where: 'id = ?',
        whereArgs: [sourceId],
      );
      if (updated == 0) {
        await txn.insert('sources', {
          'id': sourceId,
          'name': name,
          'synced_at': now,
        });
      }
    });
    return wrote;
  }

  /// Whether [sourceId] has a channel catalog `_loadChannels` would serve.
  /// Both halves are required: the `sources` row and the channel rows are
  /// written in the same transaction, but an interrupted older build, a
  /// half-migrated file, or a future writer could leave one without the other,
  /// and the read gate treats either absence as "no cache".
  static Future<bool> _hasChannelCache(
    DatabaseExecutor txn,
    String sourceId,
  ) async {
    final syncedRows = await txn.rawQuery(
      'SELECT COUNT(*) AS n FROM sources WHERE id = ? AND synced_at IS NOT NULL',
      [sourceId],
    );
    if (((syncedRows.first['n'] as int?) ?? 0) == 0) return false;
    final channelRows = await txn.rawQuery(
      'SELECT EXISTS(SELECT 1 FROM channels WHERE source_id = ?) AS n',
      [sourceId],
    );
    return ((channelRows.first['n'] as int?) ?? 0) != 0;
  }

  // ── EPG ───────────────────────────────────────────────────────────────────

  /// Rows written per committed staging transaction.
  ///
  /// Short enough that a reader queued behind one stays well inside sqflite's
  /// warning window and the UI never loses more than a frame or two; the 3 ms
  /// pause between chunks lets a waiting reader take its turn.
  static const int _epgStageChunk = 500;

  /// Rows per multi-row `INSERT` statement inside a staging transaction.
  /// 7 columns × 100 rows = 700 bound variables, under SQLite's old 999 limit.
  static const int _epgRowsPerStatement = 100;

  /// Tail of background cleanup deletes; chained so two deletes cannot race
  /// each other, awaited before the next refresh and on [close].
  Future<void> _epgCleanup = Future<void>.value();

  /// How far **back** a cached programme is kept.
  ///
  /// The EPG grid is a 25-hour window starting an hour ago, so a day and a
  /// half covers every screen that reads this cache even when the grid is
  /// opened just before midnight. Everything older is dead weight: a guide
  /// that reaches a week into the past was the single largest consumer of the
  /// phone's database (268 MiB of duplicated programme rows in the field).
  static const Duration kEpgKeepPast = Duration(hours: 36);

  /// How far **ahead** a cached programme is kept.
  ///
  /// The grid shows a day, the quick list "today", and `nowNext` one slot, so
  /// a week is already generous — while a provider's two-week guide is not
  /// free to store.
  static const Duration kEpgKeepFuture = Duration(days: 7);

  /// Applies the retention window to every cached guide.
  ///
  /// Runs once at boot (unawaited, see `main.dart`) rather than inside every
  /// guide replace: the replace already bounds a source's cache to the
  /// provider's own guide window, and trimming here keeps the *stale* sources
  /// — ones that are not refreshing — from holding a month of programmes
  /// forever. Fast enough to be housekeeping: one indexed delete per bound per
  /// source, because both bounds filter on `start`, which
  /// `idx_prog_source_start` leads with. (Filtering on `stop` instead would
  /// scan the whole 688k-row guide this exists to shrink.)
  Future<int> pruneExpiredProgrammes({DateTime? now}) async {
    final at = now ?? DateTime.now();
    // A source row is written by a library load, so a cache can outlive it
    // (a settings-only edit, a test, a failed load). The programmes themselves
    // are therefore the other half of the source list, and the union is a
    // covering scan of `idx_prog_source_start`.
    final rows = await _db.rawQuery(
      'SELECT id FROM sources UNION SELECT DISTINCT source_id FROM programmes',
    );
    var removed = 0;
    for (final row in rows) {
      final id = row['id'] as String?;
      if (id == null) continue;
      // Only the active generation: a refresh staging its replacement in
      // another generation must not have rows pruned out from under it.
      final generation = await _activeEpgGeneration(id);
      removed += await _deleteInChunks(
        'programmes',
        'source_id = ? AND generation = ? AND start < ?',
        [
          id,
          generation,
          at.subtract(kEpgKeepPast).millisecondsSinceEpoch,
        ],
      );
      removed += await _deleteInChunks(
        'programmes',
        'source_id = ? AND generation = ? AND start > ?',
        [id, generation, at.add(kEpgKeepFuture).millisecondsSinceEpoch],
      );
    }
    return removed;
  }

  /// Checkpoints the write-ahead log back into the database and truncates it.
  ///
  /// A long-lived app with concurrent reads can starve SQLite's automatic
  /// checkpoint: the field log had `Scanning a huge (278 MB) wal file`, and
  /// every later open pays that scan before the first query. `journal_size_limit`
  /// (`_configure`) caps the file after a checkpoint; this is what runs the
  /// checkpoint at the two moments it can succeed — after a bulk guide write
  /// and when the app goes to the background.
  ///
  /// Best-effort: [`PRAGMA wal_checkpoint`] returns a row, so it goes through
  /// `rawQuery` (Android's `execSQL` rejects value-returning pragmas), and a
  /// non-zero `busy` — a reader was mid-page — is reported, not thrown. The
  /// next call tries again.
  Future<int?> checkpointWal() async {
    try {
      final rows = await _db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      final busy = rows.isEmpty ? null : (rows.first['busy'] as int?);
      if (busy != null && busy != 0) {
        DiagnosticsLog.instance.add(
          'db',
          'wal checkpoint busy (a reader held a page)',
        );
      }
      return busy;
    } catch (error) {
      DiagnosticsLog.instance.add(
        'db',
        'wal checkpoint failed: ${error.runtimeType}',
      );
      return null;
    }
  }

  /// Active staged-guide generation for [sourceId]; 0 when none was ever
  /// activated (a migrated cache or a source seeded without a library).
  Future<int> _activeEpgGeneration(String sourceId) async {
    final rows = await _db.query(
      'epg_active',
      columns: ['generation'],
      where: 'source_id = ?',
      whereArgs: [sourceId],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['generation'] as int?) ?? 0;
  }

  /// Writes one bounded chunk of [rows] under [generation] in its own short
  /// transaction. Multi-row INSERTs keep the platform-channel payload small
  /// and let SQLite insert each chunk with a handful of statements instead of
  /// one operation per row.
  Future<void> _writeEpgRows(
    String sourceId,
    int generation,
    List<Programme> rows,
  ) async {
    await _db.transaction((txn) async {
      final batch = txn.batch();
      for (
        var offset = 0;
        offset < rows.length;
        offset += _epgRowsPerStatement
      ) {
        final next = offset + _epgRowsPerStatement;
        final end = next < rows.length ? next : rows.length;
        final placeholders = List.filled(
          end - offset,
          '(?, ?, ?, ?, ?, ?, ?)',
        ).join(', ');
        final args = <Object?>[];
        for (var i = offset; i < end; i++) {
          final p = rows[i];
          args
            ..add(sourceId)
            ..add(p.channelId)
            ..add(p.start.millisecondsSinceEpoch)
            ..add(p.stop.millisecondsSinceEpoch)
            ..add(p.title)
            ..add(p.description)
            ..add(generation);
        }
        batch.rawInsert(
          'INSERT INTO programmes '
          '(source_id, channel_id, start, stop, title, description, generation) '
          'VALUES $placeholders',
          args,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Atomically makes [generation] the one all reads see, and advances
  /// `epg_synced_at` in the same tiny transaction. The old generation stays in
  /// the table until its background cleanup catches up.
  Future<void> _activateEpgGeneration(String sourceId, int generation) async {
    await _db.transaction((txn) async {
      await txn.insert('epg_active', {
        'source_id': sourceId,
        'generation': generation,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.update(
        'sources',
        {'epg_synced_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [sourceId],
      );
    });
  }

  /// Discards rows a failed/cancelled staging pass wrote; the active
  /// generation and its rows are untouched.
  Future<void> _discardEpgGeneration(String sourceId, int generation) async {
    try {
      await _deleteInChunks(
        'programmes',
        'source_id = ? AND generation = ?',
        [sourceId, generation],
      );
    } catch (_) {
      // The rows are invisible either way; the next replace sweeps any
      // non-active generation at its start.
    }
  }

  /// Queues deletion of generations older than [generation] after [sourceId]
  /// is served from the new one. Runs behind [_epgCleanup] so two sweeps do
  /// not race; never delays the refresh's own completion or notification.
  void _scheduleEpgCleanup(String sourceId, int generation) {
    _epgCleanup = _epgCleanup.then((_) async {
      try {
        await _deleteInChunks(
          'programmes',
          'source_id = ? AND generation < ?',
          [sourceId, generation],
        );
      } catch (error) {
        DiagnosticsLog.instance.add(
          'db',
          'EPG old generation cleanup failed: ${error.runtimeType}',
        );
      }
    });
  }

  /// Starts a replacement: waits for the previous cleanup, then sweeps any
  /// non-active generation (legacy leftovers, a pass killed mid-write) while
  /// leaving the active guide untouched. Returns the fresh generation to stage
  /// and whether the active generation holds rows that will need the
  /// post-activation sweep (an empty/first guide needs none, so no background
  /// database work is left behind).
  Future<({int generation, bool hasPreviousRows})> _beginEpgReplace(
    String sourceId,
  ) async {
    await _epgCleanup;
    final active = await _activeEpgGeneration(sourceId);
    final previous = await _db.rawQuery(
      'SELECT 1 FROM programmes WHERE source_id = ? AND generation = ? LIMIT 1',
      [sourceId, active],
    );
    await _deleteInChunks(
      'programmes',
      'source_id = ? AND generation <> ?',
      [sourceId, active],
    );
    return (generation: active + 1, hasPreviousRows: previous.isNotEmpty);
  }

  /// Replaces every cached programme for [sourceId] with [programmes] and
  /// advances `epg_synced_at`. The replacement is staged under a fresh
  /// generation in bounded transactions — reads keep seeing the previous guide
  /// throughout — and swapped atomically, including the success-empty case (a
  /// source legitimately reporting no programmes): it activates an empty
  /// generation so stale rows disappear while the timestamp advances. A thrown
  /// [programmes] iterator or any other failure discards the staged rows,
  /// leaving the previous EPG and timestamp untouched.
  Future<void> replaceEpg(
    String sourceId,
    Iterable<Programme> programmes,
  ) async {
    final plan = await _beginEpgReplace(sourceId);
    final generation = plan.generation;
    final chunk = <Programme>[];
    Future<void> flush() async {
      if (chunk.isEmpty) return;
      final rows = List<Programme>.of(chunk);
      chunk.clear();
      await _writeEpgRows(sourceId, generation, rows);
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }

    try {
      for (final p in programmes) {
        chunk.add(p);
        if (chunk.length >= _epgStageChunk) await flush();
      }
      await flush();
      await _activateEpgGeneration(sourceId, generation);
    } catch (_) {
      await _discardEpgGeneration(sourceId, generation);
      rethrow;
    }
    if (plan.hasPreviousRows) _scheduleEpgCleanup(sourceId, generation);
  }

  /// Streamed counterpart of [replaceEpg] for a large guide ingested in
  /// bounded batches (see [BatchedEpgSource]/`parseXmltvBatched`): rows are
  /// staged under a fresh generation in short transactions while the active
  /// guide keeps serving every read, then the generation is flipped in one
  /// tiny transaction. An empty [batches] stream that completes normally is
  /// still success — the new generation has no rows, so the previous guide
  /// disappears, and the timestamp advances.
  ///
  /// Cancellation contract: [batches] must signal a mid-feed cancellation by
  /// *throwing* (e.g. [LoadCancelledException]) rather than simply ending
  /// early. Any error thrown by the stream discards the staged rows and leaves
  /// the previous guide and its old `epg_synced_at` untouched. A stream that
  /// just stops yielding and completes normally (no error) would otherwise
  /// activate whatever partial set of rows it staged as if it were the
  /// complete guide — exactly the half-fed state this method must never
  /// produce.
  Future<EpgStreamWriteMetrics> replaceEpgStream(
    String sourceId,
    Stream<List<Programme>> batches,
  ) async {
    final providerWatch = Stopwatch();
    final databaseWatch = Stopwatch();
    final plan = await _beginEpgReplace(sourceId);
    final generation = plan.generation;
    final chunk = <Programme>[];
    Future<void> flush() async {
      if (chunk.isEmpty) return;
      final rows = List<Programme>.of(chunk);
      chunk.clear();
      databaseWatch.start();
      try {
        await _writeEpgRows(sourceId, generation, rows);
      } finally {
        databaseWatch.stop();
      }
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }

    final iterator = StreamIterator<List<Programme>>(batches);
    try {
      while (true) {
        providerWatch.start();
        final hasNext = await iterator.moveNext();
        providerWatch.stop();
        if (!hasNext) break;
        for (final p in iterator.current) {
          chunk.add(p);
          if (chunk.length >= _epgStageChunk) await flush();
        }
      }
      await flush();
      databaseWatch.start();
      try {
        await _activateEpgGeneration(sourceId, generation);
      } finally {
        databaseWatch.stop();
      }
    } catch (_) {
      await _discardEpgGeneration(sourceId, generation);
      rethrow;
    }
    if (plan.hasPreviousRows) _scheduleEpgCleanup(sourceId, generation);
    return EpgStreamWriteMetrics(
      providerDuration: providerWatch.elapsed,
      databaseDuration: databaseWatch.elapsed,
    );
  }

  /// The "now" half of [nowNext]: every programme airing at a given instant
  /// across a source's channels. Keyed on `(source_id, start)` with no
  /// `channel_id` constraint — a per-source scan of all channels' programmes
  /// at once — so it is served by the covering `idx_prog_now`
  /// `(source_id, start, stop, channel_id)` index, not the
  /// `(source_id, channel_id, start)` lookup index used by
  /// `programmesForChannel(s)`. `stop` sits *in* the index precisely so the
  /// `stop > ?` term is decided from the index entry: with only
  /// `idx_prog_source_start(source_id, start)` every candidate row (roughly
  /// half a guide) needed a table lookup just to be discarded.
  static const _nowQuery =
      'SELECT channel_id, title, start, stop, description FROM programmes '
      'WHERE source_id = ? AND generation = ? AND start <= ? AND stop > ?';

  /// The "next" half of [nowNext].
  ///
  /// `INDEXED BY idx_prog_lookup` is load-bearing, not decoration. Left to
  /// itself the planner drives this off `idx_prog_source_start`, which orders
  /// by `start` and therefore has to materialise a `USE TEMP B-TREE FOR GROUP
  /// BY` over every future programme in the guide. `idx_prog_lookup`'s
  /// `(source_id, channel_id, start)` ordering delivers the groups already
  /// sorted, so the aggregation streams. Measured on a 960k-programme guide:
  /// 952 ms unpinned vs 98 ms pinned — and running `ANALYZE` makes the planner
  /// choose `idx_prog_lookup` on its own, so the hint is what a
  /// statistics-informed planner would have picked anyway. Production never
  /// runs `ANALYZE`, hence the explicit pin.
  ///
  /// `INDEXED BY` is a hard requirement: dropping or renaming
  /// `idx_prog_lookup` makes this query fail with "no query solution" rather
  /// than silently deoptimise. The v13 upgrade branch re-asserts the index for
  /// that reason, and `explainNextQueryPlan` pins the plan in tests.
  static const _nextQuery =
      'SELECT channel_id, title, MIN(start) AS start, stop, description '
      'FROM programmes INDEXED BY idx_prog_lookup '
      'WHERE source_id = ? AND generation = ? AND start > ? '
      'GROUP BY channel_id';

  /// Current and next programme per channel at time [at].
  Future<({Map<String, Programme> now, Map<String, Programme> next})> nowNext(
    String sourceId,
    DateTime at,
  ) async {
    final t = at.millisecondsSinceEpoch;
    final generation = await _activeEpgGeneration(sourceId);
    final now = <String, Programme>{};
    final next = <String, Programme>{};

    final currentRows = await _db.rawQuery(_nowQuery, [
      sourceId,
      generation,
      t,
      t,
    ]);
    for (final r in currentRows) {
      now[r['channel_id'] as String] = _rowToProgramme(r);
    }

    // SQLite returns the row matching MIN(start) for the bare columns.
    final nextRows = await _db.rawQuery(_nextQuery, [
      sourceId,
      generation,
      t,
    ]);
    for (final r in nextRows) {
      next[r['channel_id'] as String] = _rowToProgramme(r);
    }
    return (now: now, next: next);
  }

  /// The windowed counterpart of [nowNext]: now/next for an explicit list of
  /// [channelIds] instead of every channel the source has cached.
  ///
  /// Deliberately **not** wired into the live tab yet. [nowNext] returns a map
  /// covering every channel, and the live list reads it by channel id for
  /// arbitrary rows, so swapping in a windowed map would silently blank the
  /// EPG on rows outside the window — correcting that needs scroll-driven
  /// refresh in the UI. This exists so that change can be made later without
  /// also having to design the query.
  ///
  /// Both halves are `channel_id`-constrained, so both run on
  /// `idx_prog_lookup` and touch only the requested channels' index ranges.
  /// Ids are queried in chunks to stay under SQLite's bound-variable limit;
  /// duplicates and unknown ids are harmless (they simply contribute nothing).
  Future<({Map<String, Programme> now, Map<String, Programme> next})>
  nowNextForChannels(
    String sourceId,
    List<String> channelIds,
    DateTime at,
  ) async {
    final now = <String, Programme>{};
    final next = <String, Programme>{};
    if (channelIds.isEmpty) return (now: now, next: next);
    final t = at.millisecondsSinceEpoch;
    final generation = await _activeEpgGeneration(sourceId);

    for (var offset = 0; offset < channelIds.length; offset += _idChunk) {
      final chunk = channelIds.sublist(
        offset,
        (offset + _idChunk).clamp(0, channelIds.length),
      );
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final currentRows = await _db.rawQuery(
        'SELECT channel_id, title, start, stop, description FROM programmes '
        'WHERE source_id = ? AND generation = ? '
        'AND channel_id IN ($placeholders) '
        'AND start <= ? AND stop > ?',
        [sourceId, generation, ...chunk, t, t],
      );
      for (final r in currentRows) {
        now[r['channel_id'] as String] = _rowToProgramme(r);
      }
      final nextRows = await _db.rawQuery(
        'SELECT channel_id, title, MIN(start) AS start, stop, description '
        'FROM programmes WHERE source_id = ? AND generation = ? '
        'AND channel_id IN ($placeholders) '
        'AND start > ? GROUP BY channel_id',
        [sourceId, generation, ...chunk, t],
      );
      for (final r in nextRows) {
        next[r['channel_id'] as String] = _rowToProgramme(r);
      }
    }
    return (now: now, next: next);
  }

  /// Bound-variable budget per `IN (...)` query. SQLite's default
  /// `SQLITE_MAX_VARIABLE_NUMBER` is 999 on older builds; 500 leaves room for
  /// the surrounding `source_id`/time parameters everywhere this is used.
  /// Series title per episode id, resolved **episode → season → series**.
  ///
  /// The "Continue watching" rail on the series tab is built from episode rows,
  /// and an episode's `title` is the *episode* name — "Gran Dillama", not
  /// "Caminandes". A rail of those alone reads as a list of unrelated titles,
  /// which is what it was reported as.
  ///
  /// The series is two hops up, and the shape is uniform across providers:
  /// every source builds an episode with its **season** as `parent_id` and the
  /// season with the **series** (`xtream_source`, `stalker_source` and
  /// `demo_source` all do). Both hops are inner joins, so an episode whose
  /// season or series row was never cached is simply absent from the result and
  /// the caller falls back to the episode title — better than a blank line.
  ///
  /// Chunked like [nowNextForChannels] to stay under SQLite's bound-variable
  /// limit; unknown ids contribute nothing.
  Future<Map<String, String>> readSeriesTitlesForEpisodes(
    String sourceId,
    List<String> episodeIds,
  ) async {
    final out = <String, String>{};
    if (episodeIds.isEmpty) return out;
    for (var offset = 0; offset < episodeIds.length; offset += _idChunk) {
      final chunk = episodeIds.sublist(
        offset,
        (offset + _idChunk).clamp(0, episodeIds.length),
      );
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final rows = await _db.rawQuery(
        'SELECT e.id AS episode_id, series.title AS series_title '
        'FROM media_items e '
        'JOIN media_items season '
        '  ON season.source_id = e.source_id '
        ' AND season.kind = ? AND season.id = e.parent_id '
        'JOIN media_items series '
        '  ON series.source_id = e.source_id '
        ' AND series.kind = ? AND series.id = season.parent_id '
        'WHERE e.source_id = ? AND e.kind = ? '
        '  AND e.id IN ($placeholders)',
        [
          ContentKind.season.name,
          ContentKind.series.name,
          sourceId,
          ContentKind.episode.name,
          ...chunk,
        ],
      );
      for (final row in rows) {
        final title = row['series_title'] as String?;
        if (title != null && title.isNotEmpty) {
          out[row['episode_id'] as String] = title;
        }
      }
    }
    return out;
  }

  static const _idChunk = 500;

  /// Test seam: runs `EXPLAIN QUERY PLAN` for the `nowNext` "now" query with
  /// the same SQL and args, returning each row's `detail` column — lets a
  /// test assert which index serves it without depending on the full plan
  /// string shape.
  @visibleForTesting
  Future<List<String>> explainNowQueryPlan(String sourceId, DateTime at) async {
    final t = at.millisecondsSinceEpoch;
    final generation = await _activeEpgGeneration(sourceId);
    final rows = await _db.rawQuery('EXPLAIN QUERY PLAN $_nowQuery', [
      sourceId,
      generation,
      t,
      t,
    ]);
    return rows.map((r) => r['detail'] as String).toList();
  }

  /// Test seam for the "next" half of [nowNext]. The regression this guards is
  /// invisible from results alone: a plan that falls back to
  /// `idx_prog_source_start` still returns the right rows, just an order of
  /// magnitude slower via a temp B-tree.
  @visibleForTesting
  Future<List<String>> explainNextQueryPlan(
    String sourceId,
    DateTime at,
  ) async {
    final generation = await _activeEpgGeneration(sourceId);
    final rows = await _db.rawQuery('EXPLAIN QUERY PLAN $_nextQuery', [
      sourceId,
      generation,
      at.millisecondsSinceEpoch,
    ]);
    return rows.map((r) => r['detail'] as String).toList();
  }

  /// Cached programmes for one channel overlapping the `[from, to)` window,
  /// ordered by start — the catch-up guide's data source. A programme overlaps
  /// the window when it starts before `to` and ends after `from`. Served by
  /// `idx_prog_lookup(source_id, channel_id, start)`.
  Future<List<Programme>> programmesForChannel(
    String sourceId,
    String channelId, {
    required DateTime from,
    required DateTime to,
  }) async {
    final generation = await _activeEpgGeneration(sourceId);
    final rows = await _db.rawQuery(
      'SELECT channel_id, title, start, stop, description FROM programmes '
      'WHERE source_id = ? AND generation = ? '
      'AND channel_id = ? AND start < ? AND stop > ? '
      'ORDER BY start',
      [
        sourceId,
        generation,
        channelId,
        to.millisecondsSinceEpoch,
        from.millisecondsSinceEpoch,
      ],
    );
    return rows.map(_rowToProgramme).toList();
  }

  /// Programmes overlapping [from]..[to] for a batch of channels in one query
  /// (the EPG grid's visible window), grouped by channel id, each ordered by
  /// start. Channels without cached EPG simply have no entry.
  Future<Map<String, List<Programme>>> programmesForChannels(
    String sourceId,
    List<String> channelIds, {
    required DateTime from,
    required DateTime to,
  }) async {
    if (channelIds.isEmpty) return const {};
    final placeholders = List.filled(channelIds.length, '?').join(', ');
    final generation = await _activeEpgGeneration(sourceId);
    final rows = await _db.rawQuery(
      'SELECT channel_id, title, start, stop, description FROM programmes '
      'WHERE source_id = ? AND generation = ? '
      'AND channel_id IN ($placeholders) '
      'AND start < ? AND stop > ? '
      'ORDER BY channel_id, start',
      [
        sourceId,
        generation,
        ...channelIds,
        to.millisecondsSinceEpoch,
        from.millisecondsSinceEpoch,
      ],
    );
    final out = <String, List<Programme>>{};
    for (final row in rows) {
      final programme = _rowToProgramme(row);
      (out[programme.channelId] ??= []).add(programme);
    }
    return out;
  }

  Programme _rowToProgramme(Map<String, Object?> r) => Programme(
    channelId: r['channel_id'] as String,
    start: DateTime.fromMillisecondsSinceEpoch(r['start'] as int),
    stop: DateTime.fromMillisecondsSinceEpoch(r['stop'] as int),
    title: r['title'] as String,
    description: r['description'] as String?,
  );

  Future<void> close() async {
    // Awaited before the connection goes: an ingest mid-transaction does not
    // stop because the database closed — `_db.close()` would simply block on it
    // instead, with no cancellation and nothing in the log. See
    // `EpgIngestCoordinator.shutdown`.
    await epgIngest.shutdown();
    await _epgCleanup;
    await _favoritesChanged.close();
    await _favoritesReplaced.close();
    await _epgChanged.close();
    await _watchChanged.close();
    await _watchSyncRequested.close();
    await _watchReplaced.close();
    await _db.close();
  }
}
